#!/usr/bin/env python3
"""Run the official TAPNext++ recurrent tracker on a known translation on CPU or CUDA."""

import argparse
import hashlib
import json
from pathlib import Path
import resource
import sys
import time

import numpy as np
import torch


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--weights", type=Path, required=True)
    parser.add_argument("--device", choices=("cpu", "cuda"), default="cpu")
    args = parser.parse_args()
    if args.device == "cuda" and not torch.cuda.is_available():
        parser.error("CUDA was selected but the installed PyTorch runtime cannot find a CUDA device")
    sys.path.insert(0, str(args.upstream.resolve()))
    from tapnet.tapnextpp.votsp2026.model import TAPNextPP

    torch.set_num_threads(2)
    start = time.monotonic()
    model = TAPNextPP.from_checkpoint(args.weights, device=args.device, input_resolution=256)
    if args.device == "cuda":
        torch.cuda.synchronize()
        torch.cuda.reset_peak_memory_stats()
    load_seconds = time.monotonic() - start
    random = np.random.default_rng(21)
    background = random.integers(10, 60, (256, 256, 3), dtype=np.uint8)
    subject = random.integers(70, 235, (60, 60, 3), dtype=np.uint8)
    seed = np.array([[81, 103], [99, 118], [116, 130]], dtype=np.float32)
    state = None
    times = []
    errors = []
    visible = []
    for index in range(12):
        frame = background.copy()
        x, y = 68 + 3 * index, 92 + 2 * index
        frame[y:y+60, x:x+60] = subject
        start = time.monotonic()
        positions, observed, state = model.track_frame(frame, seed if index == 0 else None, state=state)
        times.append(time.monotonic() - start)
        assert positions.shape == seed.shape and np.all(np.isfinite(positions))
        if index > 0:
            errors.extend(np.linalg.norm(positions - seed - [3 * index, 2 * index], axis=-1))
            visible.extend(observed)
    median_error = float(np.median(errors))
    if median_error >= 8 or float(np.mean(visible)) < 0.8:
        raise RuntimeError(f"Reference tracker failed the translation fixture: {median_error=}, visible={np.mean(visible)}")
    with args.weights.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
    print(json.dumps({
        "model": "TAPNext++ 256",
        "device": args.device,
        "gpu": torch.cuda.get_device_name() if args.device == "cuda" else None,
        "checkpoint_sha256": digest,
        "checkpoint_bytes": args.weights.stat().st_size,
        "load_seconds": load_seconds,
        "first_frame_seconds": times[0],
        "mean_subsequent_frame_seconds": float(np.mean(times[1:])),
        "median_tracking_error_pixels": median_error,
        "visible_fraction": float(np.mean(visible)),
        "peak_cpu_rss_bytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * (1 if sys.platform == "darwin" else 1024),
        "peak_cuda_allocated_bytes": torch.cuda.max_memory_allocated() if args.device == "cuda" else None,
    }, indent=2))


if __name__ == "__main__":
    main()
