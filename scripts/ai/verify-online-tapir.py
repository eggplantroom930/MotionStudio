#!/usr/bin/env python3
"""Run Google DeepMind's standard Online TAPIR with recurrent state on CPU."""

import argparse
import hashlib
import json
from pathlib import Path
import sys
from time import perf_counter

import jax
import numpy as np


def moving_target():
    rng = np.random.default_rng(24)
    background = rng.integers(10, 65, (256, 256, 3), dtype=np.uint8)
    target = rng.integers(75, 255, (58, 66, 3), dtype=np.uint8)
    start = np.array([[85.5, 95.5], [92.5, 107.5], [101.5, 121.5]], dtype=np.float32)
    video, truth = [], []
    for index in range(10):
        dx, dy = index * 3, index * 2
        image = background.copy()
        image[80 + dy:138 + dy, 68 + dx:134 + dx] = target
        video.append(image)
        truth.append(start + np.array([dx, dy]))
    return np.asarray(video), np.asarray(truth)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True, type=Path)
    parser.add_argument("--weights", required=True, type=Path,
                        help="Trusted official Google DeepMind checkpoint. The JAX format is pickled.")
    args = parser.parse_args()
    sys.path.insert(0, str(args.upstream.resolve()))
    from tapnet.models import tapir_model
    from tapnet.utils import model_utils

    with args.weights.open("rb") as weights:
        checkpoint_sha256 = hashlib.file_digest(weights, "sha256").hexdigest()
        if checkpoint_sha256 != "6e1083f074f840ca6dc9b72e7c895eae3f4d266644dbbc6d3c3a852192855012":
            raise RuntimeError("Unexpected SHA-256 for the official Online TAPIR checkpoint")
        weights.seek(0)
        checkpoint = np.load(weights, allow_pickle=True).item()
    model = tapir_model.ParameterizedTAPIR(checkpoint["params"], checkpoint["state"], tapir_kwargs={
        "use_causal_conv": True, "bilinear_interp_with_depthwise_conv": False, "pyramid_level": 0,
    })

    @jax.jit
    def seed(frame, queries):
        grids = model.get_feature_grids(frame, is_training=False)
        return model.get_query_features(frame, False, queries, feature_grids=grids)

    @jax.jit
    def step(frame, features, context):
        grids = model.get_feature_grids(frame, is_training=False)
        result = model.estimate_trajectories(frame.shape[-3:-1], is_training=False,
                                            feature_grids=grids, query_features=features,
                                            query_points_in_video=None, query_chunk_size=64,
                                            causal_context=context, get_causal_context=True)
        tracks = result["tracks"][-1]
        visibility = model_utils.postprocess_occlusions(result["occlusion"][-1], result["expected_dist"][-1])
        return tracks, visibility, result["causal_context"]

    video, truth = moving_target()
    video = model_utils.preprocess_frames(video[None])
    queries = np.concatenate((np.zeros((len(truth[0]), 1)), truth[0, :, ::-1]), axis=1)[None].astype(np.float32)
    started = perf_counter()
    features = seed(video[:, :1], queries)
    context = model.construct_initial_causal_state(queries.shape[1], len(features.resolutions) - 1)
    points, visible = [], []
    for index in range(video.shape[1]):
        coords, valid, context = step(video[:, index:index + 1], features, context)
        points.append(np.asarray(coords)[0, :, 0])
        visible.append(np.asarray(valid)[0, :, 0])
    error = np.linalg.norm(np.asarray(points)[1:] - truth[1:], axis=-1)
    median = float(np.median(error))
    if not np.isfinite(error).all() or median > 10:
        raise RuntimeError(f"Official standard Online TAPIR translation median was {median:.2f} px")
    print(json.dumps({"backend": "official standard Online TAPIR JAX CPU", "frames": len(points),
                      "checkpoint_sha256": checkpoint_sha256,
                      "median_pixels": median, "visible_points": int(np.count_nonzero(visible)),
                      "cpu_seconds_including_jit": perf_counter() - started}, indent=2))


if __name__ == "__main__":
    main()
