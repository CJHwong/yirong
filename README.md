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
- [ ] Face mapping

## Create a Look

Choose **File > Create a Look…** or the sparkle tile in the face gallery.
The guide keeps your draft when you close its window while Yirong remains open.
The photo workspace shows the original beside a list of makeup palettes.
The copy controls stay visible while you browse styles.
Use the window toolbar to return to the previous step or continue.
The wide window fits the complete camera frame without cropping.
Choose **Expand Preview** to hide the controls, or use the green window button for full screen.
On macOS Tahoe, the workspace uses native glass buttons and capsule selectors.

1. Start the camera and take a photo, or choose an existing photo.
2. Choose one of twelve makeup looks and select its intensity.
3. Copy the photo and paste it into a new Gemini or ChatGPT chat.
4. Confirm that you pasted the photo, then copy the prompt.
5. Paste the prompt into the same chat and send the message.
6. Copy the generated image and paste it into the guide's Import stage.
7. Review the image and choose **Add to Gallery**.

You can also drop an image into the Import stage or choose a downloaded file.
The guide checks for one clear face before accepting an image.
Yirong does not send your photo or prompt to either service.
Prompts apply makeup and explicitly preserve facial structure, age, skin tone, and identifying details.
Intensity changes the makeup color and coverage, not facial proportions.
Prompts follow the app language, including Traditional Chinese for Taiwan.
The styles form three groups: Everyday, Glamour, and Creative.
Live face swaps may not preserve every makeup detail.

The main camera and live processing pause while the guide is open.
The guide starts its camera only when you request it.
Closing the guide restores the main source.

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
