# Architecture

This page explains why Yirong exists as a native app and how the swap
pipeline works.

## Why native

Yirong is native macOS end to end: SwiftUI for the interface, AVFoundation
for capture, Metal for compositing, and ONNX inference through onnxruntime's
CoreML execution provider. There is no runtime to install beyond the app
itself: one signed `.app`, and the models download on first launch.

Inference cost depends on the models, the runtime, and the hardware, not on
the language around them: about 63 ms per swap on an M1 Pro with
`inswapper_128_fp16.onnx`.

The engineering gains come from everything around the model: overlapping the
paste of one frame with the swap of the next, running the occlusion mask on
the CPU beside the swap, and reusing face tracks between frames.

## What one frame does

`inswapper` needs two things per frame: a 128x128 crop of the target face
aligned to the ArcFace 5-point template, and a 512-d identity embedding of
the source face. Everything in the pipeline exists to produce those two
inputs and to put the result back safely.

![The swap pipeline](pipeline.svg)

1. **Detect.** `det_10g_640.onnx` finds faces and their five landmarks.
   Faces seen recently are tracked, so detection can run every third frame
   while the position is reused in between.
2. **Gate.** `FaceQuality` scores the face from three signals: the detector's
   own score, the residual of the landmark alignment, and the head yaw
   computed from the landmarks. `QualityGate` smooths the score and applies
   hysteresis (stop at 0.25, resume above 0.55), so a borderline pose holds
   the last good frame instead of flickering. The bounds come from
   measurements with `qualityprobe`, not from taste: a turned face at yaw
   0.78 still swaps cleanly, a full profile at 0.94 does not.
3. **Align and embed.** A similarity transform fits the five landmarks to
   the ArcFace template. The source face's embedding comes from
   `w600k_r50_112.onnx` once, when the source face is chosen, and is reused
   for every frame.
4. **Swap.** The aligned crop goes through `inswapper_128_fp16.onnx` (or
   `hyperswap_1c_256.onnx`) with the source embedding, and the result is
   pasted back into the frame with a feathered mask.
5. **Mask.** `xseg_1_b1_coreml.onnx` segments what is in front of the face,
   such as a hand, so the swap never covers it. The mouth mask, driven by the
   106 dense landmarks, keeps your real lips so speech still matches. Colour
   matching shifts the new face towards the lighting of the frame it lands in.
6. **Enhance.** Optionally `gfpgan_1.4.onnx` restores detail in the swapped
   face.

## The models

Every model runs on its own schedule: the recogniser and the embedding map
load once per gallery face, the detector runs every third frame, and the
rest run per frame.

| File | Input | Output | What it does | Source |
|---|---|---|---|---|
| `det_10g_640.onnx` | the frame at 640x640 | face boxes and 5 landmarks each | finds the faces and gives the points that everything else aligns to | insightface buffalo_l |
| `2d106det_192.onnx` | a face crop at 192x192 | 106 dense landmarks | draws the lip outline the mouth mask keeps | insightface buffalo_l |
| `w600k_r50_112.onnx` | the source face at 112x112 | a 512-d identity vector | turns your face into the identity the swapper consumes | insightface buffalo_l |
| `emap.bin` | the 512-d identity vector | the 512-d vector inswapper expects | inswapper's own projection matrix, extracted from the model. The recogniser and the swapper were trained with different embedding spaces; this matrix bridges them | `pinmodel --emap` |
| `inswapper_128_fp16.onnx` | a 128x128 target crop plus the identity | a new 128x128 face | the swap itself | insightface, via the facefusion mirror |
| `hyperswap_1c_256.onnx` | a 256x256 target crop | a new 256x256 face | an alternative swapper with more detail, selectable in the app | facefusion |
| `xseg_1_b1_coreml.onnx` | the aligned crop at 256x256 | a 256x256 mask | what is in front of the face, so a hand stays on top | facefusion |
| `gfpgan_1.4.onnx` | a 512x512 face, aligned to the ffhq_512 template | a restored 512x512 face | optional detail restoration after the swap | facefusion |

Two details worth knowing:

- **The two templates.** Each consumer re-crops the face with its own
  alignment template: the swapper uses ArcFace's 5-point template, the
  enhancer uses ffhq_512, the occluder rescales the swapper's crop to its own
  256. A transform between templates is computed from landmarks, not
  invented.
- **`emap.bin` exists because the recogniser and the swapper disagree.** The
  identity vector from `w600k_r50` is not in the space `inswapper` was
  trained on. Multiplying by the projection matrix stored inside inswapper
  converts it. Get this wrong and the swap aligns correctly but shows the
  wrong person.

These files carry insightface's terms, which restrict them to personal and
research use. The app downloads them on setup and never ships them.

## CoreML and shape pinning

CoreML refuses a graph with an unbounded dimension and silently drops the
model to the CPU, where it runs an order of magnitude slower. One measured
case put 137 of 166 nodes on the CPU and cost about 474 ms a frame.
The Swift model tools pin every input to a fixed batch of one, and
turn some transposed convolutions' padding into crops, so every model stays
on the ANE and GPU.

## Code layout

| | |
|---|---|
| `Sources/FaceSwapKit` | the pipeline: detection, alignment, quality, swapping, masking. No UI. |
| `Sources/Yirong` | the app: windows, camera and window capture, the gallery, Create a Look |
| `Sources/swapimage`, `Sources/swapvideo`, … | the command-line tools, each a thin driver over FaceSwapKit |
| `Scripts/` | dependency and model setup, app assembly |
| `Protos/` | a partial ONNX schema for the shape-pinning tool |