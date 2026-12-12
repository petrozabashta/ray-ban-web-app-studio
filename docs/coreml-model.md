# Core ML super-resolution model

The repository does not include model weights. Supply a model whose licence permits your intended use and distribution; record its source and licence before bundling it.

## Model contract

Quality looks for `GlassesZoomSR.mlmodelc` in the app bundle. The model must expose exactly one image input and one image output, with the output larger than the input in both dimensions. The app reads the image feature names and dimensions from the model description.

The enhancer processes the oriented frame or selected square ROI in fixed-size tiles, with 16 pixels of overlap. It caps a frame at 64 tiles and 20 million output pixels. Core ML uses `.all` compute units. If the model is missing, invalid, or fails during prediction, the frame is processed by the Balanced Core Image path instead; the UI reports that fallback.

## Conversion

Provide a TorchScript image-to-image model and convert it on a machine with PyTorch and `coremltools` installed:

```powershell
python ios/tools/convert_model.py path\to\licensed-model.pt
```

By default, the script writes `ios/FrameLoop/GlassesZoomSR.mlpackage`, with FP16 weights and a 256×256 RGB input contract. The input scale defaults to `1/255`; pass `--input-scale` and `--input-bias R G B` when the model uses different preprocessing. The supplied model must accept one RGB tensor and return one RGB tensor with a larger width and height.

Add the generated `.mlpackage` to the `FrameLoop` app target in Xcode so Xcode compiles it into the app bundle as `GlassesZoomSR.mlmodelc`. Do not commit the package unless its size and licence permit it; the app remains usable without the model.

## Validation status

CI checks compilation and the missing-model Balanced fallback. No model is included, so model conversion, inference quality, memory use, frame time, thermal behaviour, and Neural Engine usage have not been verified. Measure those on the target iPhone and record results in [benchmarks.md](./benchmarks.md).
