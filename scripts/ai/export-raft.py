#!/usr/bin/env python3
"""Convert the pinned TorchVision RAFT checkpoints and test a known translation."""

import argparse
import hashlib
import json
from pathlib import Path
import resource
import time

import numpy as np
import onnx
import onnxruntime as ort
import torch
from torch import nn
from torchvision.models.optical_flow import raft_large, raft_small

EDGE = 256


class Flow(nn.Module):
    def __init__(self, variant, weights):
        super().__init__()
        self.model = (raft_small if variant == "raft-small" else raft_large)(weights=None)
        self.model.load_state_dict(torch.load(weights, weights_only=True, map_location="cpu"))
        self.updates = 12 if variant == "raft-small" else 16

    def forward(self, first, second):
        return self.model(first * (2 / 255) - 1, second * (2 / 255) - 1, num_flow_updates=self.updates)[-1]


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("variant", choices=("raft-small", "raft-large"))
    parser.add_argument("--weights", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    torch.set_num_threads(2)
    model = Flow(args.variant, args.weights).eval()
    random = np.random.default_rng(32)
    image = random.integers(23, 230, (1, 3, EDGE, EDGE), dtype=np.uint8).astype(np.float32)
    shifted = np.roll(image, (4, 7), axis=(2, 3))
    args.out.mkdir(parents=True, exist_ok=True)
    file = args.out / (args.variant + ".onnx")
    inputs = (torch.from_numpy(image), torch.from_numpy(shifted))
    with torch.inference_mode():
        torch.onnx.export(model, inputs, str(file), dynamo=False, opset_version=20,
                          input_names=["first", "second"], output_names=["flow"])
        expected = model(*inputs).numpy()
    onnx.checker.check_model(str(file))
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    options.inter_op_num_threads = 1
    session = ort.InferenceSession(str(file), sess_options=options, providers=["CPUExecutionProvider"])
    start = time.monotonic()
    actual, = session.run(None, {"first": image, "second": shifted})
    elapsed = time.monotonic() - start
    assert actual.shape == (1, 2, EDGE, EDGE)
    assert np.all(np.isfinite(actual))
    valid = actual[0, :, 32:-32, 32:-32]
    parity = float(np.max(np.abs(expected - actual)))
    translation = float(np.median(np.linalg.norm(valid - np.array([7, 4])[:, None, None], axis=0)))
    if parity >= 0.15 or translation >= 2:
        raise RuntimeError(f"Flow check failed: {parity=}, {translation=}")
    report = {
        "model": args.variant,
        "model_bytes": file.stat().st_size,
        "model_sha256": digest(file),
        "checkpoint_sha256": digest(args.weights),
        "cpu_seconds": elapsed,
        "fixture_median_endpoint_error_pixels": translation,
        "max_pytorch_onnx_delta_pixels": parity,
        "peak_conversion_and_validation_rss_bytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * 1024,
    }
    (args.out / (args.variant + ".json")).write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
