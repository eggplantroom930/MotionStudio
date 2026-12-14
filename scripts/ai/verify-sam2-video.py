#!/usr/bin/env python3
"""Validate a pinned SAM 2.1 video checkpoint using the upstream CPU predictor."""

import argparse
import hashlib
import json
from pathlib import Path
import resource
import sys
from tempfile import TemporaryDirectory
from time import perf_counter

import numpy as np
from PIL import Image
import torch


def write_fixture(directory):
    rng = np.random.default_rng(55)
    width, height = 256, 160
    background = rng.integers(25, 55, (height, width, 3), dtype=np.uint8)
    subject = rng.integers((72, 105, 167), (148, 184, 255), (38, 58, 3), dtype=np.uint8)
    target_masks = []
    for index in range(8):
        x, y = 45 + index * 11, 54 + index * 4
        frame = background.copy()
        frame[23:46, 183:230] = (202, 88, 44)
        frame[y:y + 38, x:x + 58] = subject
        Image.fromarray(frame).save(directory / f"{index:04d}.jpg", quality=96)
        mask = np.zeros((height, width), dtype=bool)
        mask[y:y + 38, x:x + 58] = True
        target_masks.append(mask)
    return target_masks


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--weights", type=Path, required=True)
    args = parser.parse_args()
    sys.path.insert(0, str(args.upstream.resolve()))
    from sam2.build_sam import build_sam2_video_predictor

    torch.set_num_threads(4)
    with args.weights.open("rb") as checkpoint:
        checkpoint_hash = hashlib.file_digest(checkpoint, "sha256").hexdigest()
    with TemporaryDirectory() as temporary, torch.inference_mode():
        directory = Path(temporary)
        expected = write_fixture(directory)
        with torch.random.fork_rng(devices=[]):
            torch.manual_seed(55)
            predictor = build_sam2_video_predictor("configs/sam2.1/sam2.1_hiera_t.yaml", str(args.weights.resolve()),
                                                   device="cpu", apply_postprocessing=False)
        started = perf_counter()
        state = predictor.init_state(video_path=temporary, offload_video_to_cpu=True)
        predictor.add_new_mask(state, frame_idx=0, obj_id=1, mask=expected[0])
        scores = {}
        for index, objects, logits in predictor.propagate_in_video(state):
            if list(objects) != [1] or logits.shape != (1, 1, *expected[index].shape):
                raise RuntimeError(f"Unexpected video prediction at frame {index}: {objects}, {logits.shape}")
            actual = logits[0, 0].numpy() > 0
            scores[index] = float(np.logical_and(actual, expected[index]).sum() /
                                  np.logical_or(actual, expected[index]).sum())
        elapsed = perf_counter() - started

    if sorted(scores) != list(range(len(expected))):
        raise RuntimeError(f"Missing video frames: {scores}")
    propagated = [scores[index] for index in range(1, len(scores))]
    if min(propagated) < 0.60 or float(np.median(propagated)) < 0.75:
        raise RuntimeError(f"SAM 2.1 failed the moving-mask video fixture: {scores}")
    print(json.dumps({
        "checkpoint_sha256": checkpoint_hash,
        "backend": "official SAM 2.1 Tiny PyTorch CPU video predictor",
        "frame_iou": scores,
        "median_propagated_iou": float(np.median(propagated)),
        "cpu_seconds": elapsed,
        "peak_rss_bytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * (1 if sys.platform == "darwin" else 1024),
    }, indent=2))


if __name__ == "__main__":
    main()
