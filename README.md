# 易容 Yirong

A native macOS face-swap app.

易容術 is the art of disguise from wuxia: altering your appearance to pass
as someone else. Built with
SwiftUI, AVFoundation capture and Metal compositing, while keeping the same
ONNX models and the same CoreML execution provider.

## Why

Scripted toolkits are a packaging dead end on macOS.
the system runtime is too old for
current onnxruntime. A native app removes the whole problem and ships as a
signed `.app`.

Performance is not the motivation. Inference cost is identical, because Swift
calls the same CoreML kernels through the same runtime. Measured on an M1 Pro
with `inswapper_128_fp16.onnx`:

| Host | Median per swap |
|---|---|
| Reference + onnxruntime | 63.0 ms |
| Swift + onnxruntime C API | 63.0 ms |

## Setup

```sh
./Scripts/fetch-deps.sh     # downloads the prebuilt onnxruntime for arm64
swift build -c release
```

```sh
./Scripts/fetch-models.sh          # what the app loads
./Scripts/fetch-models.sh --all    # plus everything modelbench compares
```

Models are not committed. `fetch-models.sh` downloads them, extracts inswapper's
embedding map, and runs `the model preparation` to pin the shapes CoreML needs.
Detection, recognition and landmarks come from insightface's buffalo_l, which it
copies from `~/.insightface` if present.

## Status

- [x] onnxruntime C API from Swift with the CoreML provider
- [x] Camera capture, preview, and the full swap pipeline
- [x] Models fetched and prepared on first launch, not shipped
- [x] Face gallery, with photographs taken from the camera
- [x] Mouth mask, opacity, sharpening, occlusion, quality gating
- [x] Video export and preview recording, both from the app
- [x] English and Traditional Chinese
- [ ] Virtual camera, so the result can be used in a call
- [ ] Developer ID signing and notarisation
- [ ] Face mapping, NSFW filter

## Tools

| | |
|---|---|
| `swapimage` | swap a still image |
| `swapvideo` | swap a video file, with `--enhance` for restoration |
| `modelbench` | compare swapper models on speed and identity |
| `pipebench` | time each pipeline stage |
| `ortprobe` | load and time any model |
| `fetchmodels` | download and prepare the models |
| `pinmodel` | pin a model's shapes, or pull out its embedding map |
| `qualityprobe` | print the pose and confidence signals for a face |
| `occlprobe` | write out the occlusion mask |

## Architecture notes

`inswapper` needs two things per frame: a 128x128 crop of the target face
aligned to the ArcFace 5-point template, and a 512-d identity embedding of the
source face. Vision can supply landmarks but cannot supply the embedding, so
ArcFace stays an ONNX model regardless of which detector is used.
