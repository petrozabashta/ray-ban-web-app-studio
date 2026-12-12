#!/usr/bin/env python3

import argparse
from pathlib import Path

import coremltools as ct
import torch


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Convert a TorchScript image super-resolution model to FP16 Core ML."
    )
    parser.add_argument("model", type=Path, help="TorchScript model file")
    parser.add_argument(
        "--output",
        type=Path,
        default=Path("ios/FrameLoop/GlassesZoomSR.mlpackage"),
        help="Output Core ML package path",
    )
    parser.add_argument("--input-size", type=int, default=256)
    parser.add_argument("--input-name", default="input")
    parser.add_argument("--output-name", default="output")
    parser.add_argument("--input-scale", type=float, default=1.0 / 255.0)
    parser.add_argument(
        "--input-bias",
        type=float,
        nargs=3,
        default=(0.0, 0.0, 0.0),
        metavar=("R", "G", "B"),
    )
    args = parser.parse_args()

    if not args.model.is_file():
        parser.error(f"model file does not exist: {args.model}")
    if args.input_size <= 16:
        parser.error("--input-size must be greater than the app's tile overlap")

    module = torch.jit.load(str(args.model), map_location="cpu").eval()
    sample = torch.zeros((1, 3, args.input_size, args.input_size), dtype=torch.float32)
    with torch.inference_mode():
        sample_output = module(sample)
    if (
        not isinstance(sample_output, torch.Tensor)
        or sample_output.ndim != 4
        or sample_output.shape[0] != 1
        or sample_output.shape[1] != 3
        or sample_output.shape[2] <= args.input_size
        or sample_output.shape[3] <= args.input_size
    ):
        parser.error(
            "model must accept one RGB image tensor and return one upscaled RGB image tensor"
        )

    traced = torch.jit.trace(module, sample, check_trace=True)
    converted = ct.convert(
        traced,
        source="pytorch",
        inputs=[
            ct.ImageType(
                name=args.input_name,
                shape=tuple(sample.shape),
                scale=args.input_scale,
                bias=list(args.input_bias),
                color_layout=ct.colorlayout.RGB,
            )
        ],
        outputs=[
            ct.ImageType(
                name=args.output_name,
                color_layout=ct.colorlayout.RGB,
            )
        ],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT16,
    )

    args.output.parent.mkdir(parents=True, exist_ok=True)
    converted.save(str(args.output))
    print(f"Saved FP16 Core ML model: {args.output}")


if __name__ == "__main__":
    main()
