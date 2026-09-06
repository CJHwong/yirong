# 易容 Yirong

A native macOS face-swap app. 易容術 is the art of disguise from wuxia:
altering your appearance to pass as someone else.

Yirong swaps a face from your gallery onto a live camera, another app's
window, or a video file. It runs the ONNX models on your Mac through
onnxruntime with the CoreML execution provider. Nothing leaves the machine.

- Live camera swap with a face gallery
- A guided **Create a Look** window that drives Gemini or ChatGPT to apply
  makeup to a photo of you, then imports the result back into the gallery
- Video export and preview recording
- English and Traditional Chinese (Taiwan) interfaces and prompts

## Requirements

A Mac with Apple Silicon, macOS 14 or newer, and Xcode's toolchain.

## Quick start

```sh
./Scripts/fetch-deps.sh     # downloads the prebuilt onnxruntime for arm64
./Scripts/fetch-models.sh   # downloads and prepares the models
./Scripts/make-app.sh       # assembles build/Yirong.app
open build/Yirong.app
```

The models are large and separately licensed, so they are never committed.
`fetch-models.sh` downloads them, extracts inswapper's embedding map, and pins
the input shapes CoreML needs.

## Documentation

| | |
|---|---|
| [Getting started](docs/getting-started.md) | build, run, and take your first swap |
| [Create a Look](docs/create-a-look.md) | the guided makeup workflow |
| [Tools](docs/tools.md) | the command-line tools shipped with the package |
| [Architecture](docs/architecture.md) | why native, and how the pipeline works |

## Status

- [x] onnxruntime C API from Swift with the CoreML provider
- [x] Camera, window, and video-file capture
- [x] Face gallery, with photographs taken from the camera
- [x] Mouth mask, opacity, sharpening, occlusion, quality gating
- [x] Video export and preview recording, both from the app
- [x] Create a Look, with Gemini and ChatGPT
- [x] English and Traditional Chinese, switchable in the app
- [ ] Virtual camera, so the result can be used in a call
- [ ] Developer ID signing and notarisation
- [ ] Face mapping

## Models

`fetch-models.sh` downloads the models from
[insightface](https://github.com/deepinsight/insightface) and the
[facefusion](https://huggingface.co/facefusion) mirrors, and prepares them
for CoreML. How they work together is in [Architecture](docs/architecture.md).

| File | Role |
|---|---|
| `det_10g_640.onnx` | finds faces and their five landmarks |
| `w600k_r50_112.onnx` | turns the source face into the identity the swapper consumes |
| `2d106det_192.onnx` | dense landmarks for the mouth mask |
| `emap.bin` | inswapper's projection matrix, extracted from the model at setup |
| `inswapper_128_fp16.onnx` | the swap itself |
| `hyperswap_1c_256.onnx` | an alternative swapper with more detail |
| `xseg_1_b1_coreml.onnx` | masks what is in front of the face |
| `gfpgan_1.4.onnx` | optional face restoration after the swap |

## Acknowledgments

Inspired by [Deep-Live-Cam](https://github.com/hacksider/deep-live-cam).