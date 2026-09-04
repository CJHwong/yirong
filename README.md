# yirong-swift

A native macOS face-swap app. Built with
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

Models are not committed. Place them in `Models/`:

- `inswapper_128_fp16.onnx` - the face swapper
- `w600k_r50.onnx` - ArcFace recognition, produces the source identity embedding
- `det_10g.onnx` - SCRFD face detection (only if not using Vision)

## Status

- [x] onnxruntime C API callable from Swift with the CoreML provider
- [ ] AVFoundation capture and preview
- [ ] Face detection and 5-point alignment
- [ ] Swap and composite
- [ ] SwiftUI controls

## Architecture notes

`inswapper` needs two things per frame: a 128x128 crop of the target face
aligned to the ArcFace 5-point template, and a 512-d identity embedding of the
source face. Vision can supply landmarks but cannot supply the embedding, so
ArcFace stays an ONNX model regardless of which detector is used.
