#!/usr/bin/env python3
"""Check CoTracker3 visibility and geometry on MotionStudio's rotating-subject fixture."""

import argparse
from itertools import combinations
import json
from pathlib import Path
import cv2
import numpy as np
import onnxruntime as ort
from PIL import Image


def fit(source, target):
    rows = [[x, -y, 1, 0] if axis == 0 else [y, x, 0, 1] for x, y in source for axis in range(2)]
    a, b, dx, dy = np.linalg.lstsq(rows, target.ravel(), rcond=None)[0]
    return np.array([[a, b], [-b, a]]), np.array([dx, dy])


def accepted(source, target, scores, floor):
    enabled = np.where(scores >= floor)[0]
    best = []
    for a, b in combinations(enabled, 2):
        if np.linalg.norm(source[a] - source[b]) < 1:
            continue
        matrix, displacement = fit(source[[a, b]], target[[a, b]])
        matching = np.linalg.norm(source[enabled] @ matrix + displacement - target[enabled], axis=1) <= 3
        inliers = enabled[matching]
        if len(inliers) > len(best):
            best = inliers
    return best if len(best) >= 4 and len(best) * 2 >= len(enabled) else []


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", type=Path)
    parser.add_argument("video", type=Path)
    args = parser.parse_args()
    fixture = cv2.VideoCapture(str(args.video))
    decoded = []
    try:
        for _ in range(25):
            ok, frame = fixture.read()
            if not ok:
                raise ValueError("The test video ended before frame 25")
            decoded.append(cv2.cvtColor(frame, cv2.COLOR_BGR2RGB))
    finally:
        fixture.release()
    video = np.stack(decoded)
    assert video.shape == (25, 208, 320, 3)
    source = np.array([[76 + 92*x, 50 + 76*y] for y in (0.22, 0.5, 0.78) for x in (0.22, 0.5, 0.78)])
    config = ort.SessionOptions()
    config.intra_op_num_threads = 2
    config.inter_op_num_threads = 1
    session = ort.InferenceSession(str(args.model), sess_options=config, providers=["CPUExecutionProvider"])
    assert session.get_inputs()[0].shape == [1, 32, 3, 256, 256]
    for height in (256, 166):
        image_scale = np.array([256 / 320, height / 208])
        image_offset = np.array([0, (256 - height) // 2])
        queries = np.column_stack([np.zeros(len(source)), source * image_scale + image_offset - 0.5])
        raster = np.zeros((25, 256, 256, 3), dtype=np.uint8)
        row = (256 - height) // 2
        for i, image in enumerate(video):
            raster[i, row:row+height] = Image.fromarray(image).resize((256, height), Image.Resampling.BILINEAR)
        for padding in ["edge", "reflect"]:
            frames = np.pad(raster, [(0, 7), (0, 0), (0, 0), (0, 0)], mode=padding)
            coords, confidence = session.run(None, {"video": frames.transpose(0, 3, 1, 2)[None].astype(np.float32),
                                                     "queries": queries[None].astype(np.float32)})
            fits = {}
            for threshold in (0.42, 0.35, 0.3, 0.25):
                errors = []
                lost = []
                for index in range(1, 25):
                    winners = accepted(queries[:, 1:], coords[0, index], confidence[0, index], threshold)
                    if len(winners) == 0:
                        lost.append(index)
                        continue
                    matrix, offset = fit(queries[winners, 1:], coords[0, index, winners])
                    center = (queries[:, 1:].mean(axis=0) @ matrix + offset - image_offset + 0.5) / image_scale
                    errors.append(float(np.linalg.norm(center - [122 + 1.35 * index, 88 + 0.73 * index])))
                fits[str(threshold)] = {"lost": lost, "median_error_pixels": float(np.median(errors)) if errors else None,
                                        "worst_error_pixels": max(errors, default=None)}
            print(json.dumps({"input_height": height, "padding": padding, "fit": fits}))
            if height == 166 and padding == "edge":
                production = fits["0.42"]
                if production["lost"] or production["worst_error_pixels"] is None or production["worst_error_pixels"] > 2:
                    raise RuntimeError("The aspect-preserving tracking fixture exceeded its coverage or error bound")


if __name__ == "__main__":
    main()
