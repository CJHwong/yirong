# Tools

The package ships the app and a set of command-line tools. Build them all
with `swift build -c release`; each lands in `.build/release/`. Every tool
loads its models from `Models/`, or from the directory in `YR_MODELS`.

## The app

| | |
|---|---|
| `Yirong` | the app itself. Run it as a bundle (`Scripts/make-app.sh`) so macOS grants it camera access. |

## Swapping

| | |
|---|---|
| `swapimage` | swap a still image: `swapimage source.jpg target.jpg -o out.jpg`. `--enhance` runs the face restorer on the result. |
| `swapvideo` | swap a video file: `swapvideo source.jpg input.mov -o out.mov`. `--enhance` restores each swapped face. |

## Benchmarks and probes

| | |
|---|---|
| `modelbench` | compare swapper models on speed and identity preservation |
| `pipebench` | time each pipeline stage on a camera or a video, and sweep CoreML settings |
| `ortprobe` | load any ONNX model and time its providers |
| `qualityprobe` | print the detector score, landmark residual, roll, and yaw for every face in an image. The quality-gate bounds in [Architecture](architecture.md) come from its numbers. |
| `occlprobe` | write out the occlusion mask as an image |

## Model maintenance

| | |
|---|---|
| `fetchmodels` | download and prepare the models, the same work as `Scripts/fetch-models.sh` |
| `pinmodel` | pin a model's dynamic shapes to fixed values, or extract inswapper's embedding map. The pinned copies are what CoreML accepts. |

The shell scripts in `Scripts/` wrap the same work for a fresh clone and
add dependency download and app assembly.