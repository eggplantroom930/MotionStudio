#!/usr/bin/env python3
"""Export the pinned VerLab XFeat checkpoint for the native recovery tracker."""
import argparse
import hashlib
import json
from pathlib import Path
import sys

import numpy as np
import onnx
import onnxruntime as ort
import torch
from torch import nn
from torch.nn import functional as F

EDGE = 384
FEATURES = 1024
CHECKPOINT_SHA256 = "0f5187fd7bedd26c7fe6acc9685444493a165a35ecc087b33c2db3627f3ea10b"


class SparseXFeat(nn.Module):
    """Fixed-size version of the upstream sparse detection and sampling path."""

    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, image):
        dense, logits, reliability = self.model(image)
        heat = F.pixel_shuffle(logits.softmax(dim=1)[:, :64], 8)
        peak = (F.max_pool2d(heat, 5, 1, 2) == heat) & (heat > 0.05)
        coordinates = torch.arange(EDGE, device=image.device, dtype=image.dtype)
        y, x = torch.meshgrid(coordinates, coordinates, indexing="ij")
        dense_grid = torch.stack((x, y), dim=-1)[None] * (2.0 / (EDGE - 1)) - 1
        reliability_at_pixel = F.grid_sample(reliability, dense_grid, mode="bilinear", align_corners=False)
        response = torch.where(peak, heat * reliability_at_pixel, 0.0).flatten(1)
        scores, pixels = response.topk(FEATURES, dim=1)
        positions = torch.stack(((pixels % EDGE).to(image.dtype), torch.div(pixels, EDGE, rounding_mode="floor").to(image.dtype)), dim=-1)
        grid = positions[:, :, None] * (2.0 / (EDGE - 1)) - 1
        descriptors = F.grid_sample(F.normalize(dense, dim=1), grid, mode="bicubic", align_corners=False)
        return positions, scores, F.normalize(descriptors.squeeze(-1).transpose(1, 2), dim=-1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True, type=Path)
    parser.add_argument("--weights", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    with args.weights.open("rb") as handle:
        actual = hashlib.file_digest(handle, "sha256").hexdigest()
    if actual != CHECKPOINT_SHA256:
        raise SystemExit("XFeat checkpoint SHA-256 mismatch")

    sys.path.insert(0, str(args.upstream.resolve()))
    from modules.model import XFeatModel

    torch.set_num_threads(2)
    backbone = XFeatModel().eval()
    backbone.load_state_dict(torch.load(args.weights, map_location="cpu", weights_only=True), strict=True)
    model = SparseXFeat(backbone).eval()
    rng = np.random.default_rng(11)
    patches = rng.integers(18, 239, size=(1, 1, EDGE // 4, EDGE // 4)).astype(np.float32)
    textured = patches.repeat(4, axis=2).repeat(4, axis=3)
    tensor = torch.from_numpy(textured)
    args.out.mkdir(parents=True, exist_ok=True)
    path = args.out / "xfeat.onnx"
    with torch.inference_mode():
        torch.onnx.export(model, (tensor,), path, opset_version=18, dynamo=False, input_names=["image"],
                          output_names=["keypoints", "scores", "descriptors"])
        reference = [value.numpy() for value in model(tensor)]
    onnx.checker.check_model(path)
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    session = ort.InferenceSession(str(path), sess_options=options, providers=["CPUExecutionProvider"])
    positions, scores, descriptions = session.run(None, {"image": textured})
    assert positions.shape == (1, FEATURES, 2) and scores.shape == (1, FEATURES) and descriptions.shape == (1, FEATURES, 64)
    present = reference[1] > 1e-5
    assert int(present.sum()) > 40
    np.testing.assert_allclose(scores, reference[1], atol=0.0001)
    # Ties can change TopK order across runtimes. Match by pixel before comparing descriptors.
    actual_by_pixel = {tuple(pixel): description for pixel, description, score in zip(positions[0], descriptions[0], scores[0]) if score > 1e-5}
    errors = []
    for pixel, descriptor in zip(reference[0][present], reference[2][present]):
        comparable = actual_by_pixel.get(tuple(pixel))
        if comparable is not None:
            errors.append(float(np.abs(comparable - descriptor).max()))
    assert len(errors) >= int(present.sum()) * 0.995
    assert max(errors) < 0.005
    report = {
        "checkpoint_sha256": CHECKPOINT_SHA256,
        "input_edge": EDGE,
        "valid_keypoints": int((scores > 1e-5).sum()),
        "matching_keypoints": len(errors),
        "maximum_descriptor_difference": max(errors),
        "onnx_bytes": path.stat().st_size,
    }
    (args.out / "xfeat.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
