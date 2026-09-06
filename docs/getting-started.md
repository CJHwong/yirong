# Getting started

This tutorial takes you from a fresh clone to your first live face swap.
The model setup is a Swift tool in the package, so it needs nothing beyond
the build.

## 1. Build

```sh
./Scripts/fetch-deps.sh     # once; downloads onnxruntime 1.29.0 for arm64
swift build -c release
```

`fetch-deps.sh` needs `curl` and `tar`, which macOS ships. The build links
against `Vendor/onnxruntime/lib/libonnxruntime.dylib` through an rpath, so the
download must land there before the first build.

## 2. Fetch the models

You can skip this step: the app downloads the models itself on first launch,
with a progress screen. To prepare them from the command line instead:

```sh
./Scripts/fetch-models.sh
```

This downloads about 600 MB: insightface's buffalo_l pack (detector,
recogniser, landmark model), the inswapper and hyperswap swappers, the
occluder, and the enhancer. It then extracts inswapper's embedding map and
pins each model's input shapes, which CoreML requires. The prepared copies
land in `Models/` next to the originals.

`./Scripts/fetch-models.sh --all` also fetches every swapper `modelbench`
compares. You only need that for benchmarking.

## 3. Run

```sh
./Scripts/make-app.sh
open build/Yirong.app
```

The bundle matters: macOS grants camera access to a bundle identifier, so a
bare SwiftPM binary either fails or gets billed to your terminal.

On first launch the app asks for camera access and seeds the face gallery
with sample faces. Allow the camera.

## 4. Your first swap

1. Pick a camera under **Source** in the inspector.
2. The gallery under **Source Face** starts with sample faces. Select one, or
   add your own with the **Add Face** tile, and it becomes the swap source.
3. Turn on **Swapping** in the toolbar.
4. Sit in frame. The preview shows the selected face in place of yours.

Tuning lives in the inspector: mouth masking, opacity, sharpening, occlusion,
lighting match, and the quality gate. Every control carries a tooltip.

## 5. Swap a video file

```sh
.build/release/swapvideo face.jpg input.mov -o output.mov --enhance
```

See [Tools](tools.md) for every flag and the other command-line tools.

## If something fails

- **Camera permission denied.** System Settings, Privacy & Security, Camera:
  enable Yirong, then restart the app.
- **Models missing at launch.** Run `./Scripts/fetch-models.sh` and check
  `Models/` holds the `.onnx` files.
- **Swap looks twisted at the edges of the frame.** That is the quality gate
  holding the last good frame. See [Architecture](architecture.md) for how
  the gate decides.