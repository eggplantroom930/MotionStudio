#!/usr/bin/env python3
"""Export and verify the official tracking checkpoints against ONNX Runtime CPU."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import resource
import sys
import time

import numpy as np
import onnx
import onnxruntime as ort
import torch
from torch import nn
from torch.onnx import symbolic_helper
from torch.onnx.symbolic_opset11 import squeeze as export_scalar_squeeze

FRAMES = 16
EDGE = 256
POINTS = 9
OPSET = 20


@symbolic_helper.parse_args("v", "v", "i", "i", "b")
def grid_sample(graph, source, grid, interpolation, padding, align_corners):
    # ONNX opset 20 extends GridSample to volumes. The PyTorch legacy exporter
    # still maps to the older image-only implementation unless overridden.
    return graph.op("GridSample", source, grid,
                    mode_s=("linear", "nearest", "cubic")[interpolation],
                    padding_mode_s=("zeros", "border", "reflection")[padding],
                    align_corners_i=int(align_corners))


def squeeze(graph, source, axes=None):
    if axes is not None and axes.node().kind() == "onnx::Constant":
        value = symbolic_helper._node_get(axes.node(), "value")
        if isinstance(value, torch.Tensor) and value.ndim == 1:
            return graph.op("Squeeze", source, axes)
    return export_scalar_squeeze(graph, source, axes)


def ordered_queries(graph, count, *unused):
    # TAPIR permutes then unpermutes independent queries. A single fixed query
    # batch needs no random permutation at inference time.
    zero = graph.op("Constant", value_t=torch.tensor(0, dtype=torch.int64))
    one = graph.op("Constant", value_t=torch.tensor(1, dtype=torch.int64))
    return graph.op("Range", zero, count, one)


class CoTracker(nn.Module):
    def __init__(self, checkpoint):
        super().__init__()
        from cotracker.models.core.cotracker.cotracker3_offline import CoTrackerThreeOffline
        self.model = CoTrackerThreeOffline(stride=4, corr_radius=3, window_len=60, model_resolution=(EDGE, EDGE))
        if checkpoint:
            weights = torch.load(checkpoint, map_location="cpu", weights_only=True)
            self.model.load_state_dict(weights.get("model", weights), strict=True)
        from cotracker.models.core.model_utils import get_points_on_a_grid
        support = get_points_on_a_grid(4, (EDGE, EDGE), device="cpu")
        self.register_buffer("support", torch.cat((torch.zeros_like(support[..., :1]), support), dim=-1))

    def forward(self, video, queries):
        tracks, visibility, confidence, _ = self.model(video, torch.cat((queries, self.support), dim=1), iters=6)
        return tracks[:, :, :POINTS], (visibility * confidence)[:, :, :POINTS]


class TAPIR(nn.Module):
    def __init__(self, checkpoint, variant):
        super().__init__()
        from tapnet.torch.tapir_model import TAPIR as UpstreamTAPIR
        standard = variant == "tapir-standard"
        self.model = UpstreamTAPIR(pyramid_level=0 if standard else 1, extra_convs=not standard,
                                  use_casual_conv=variant == "tapir-online-boots")
        if checkpoint:
            self.model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True), strict=True)

    def forward(self, video, queries):
        tapir_video = video.permute(0, 1, 3, 4, 2) * (2.0 / 255.0) - 1.0
        tapir_queries = torch.stack((queries[..., 0], queries[..., 2] + 0.5, queries[..., 1] + 0.5), dim=-1)
        result = self.model(tapir_video, tapir_queries, refinement_resolutions=[(EDGE, EDGE)])
        points = result["tracks"].transpose(1, 2) - 0.5
        confidence = (1 - result["occlusion"].sigmoid()) * (1 - result["expected_dist"].sigmoid())
        return points, confidence.transpose(1, 2)


def fixture(occlusion=False):
    rng = np.random.default_rng(24)
    background = rng.integers(10, 65, (3, EDGE, EDGE), dtype=np.uint8)
    subject = rng.integers(70, 255, (3, 65, 65), dtype=np.uint8)
    video = np.repeat(background[None, None], FRAMES, axis=1)
    queries = np.array([[[0, x, y] for y in (89, 105, 121) for x in (79, 95, 111)]], dtype=np.float32)
    truth = []
    for frame in range(FRAMES):
        x, y = 64 + frame * 3, 74 + frame * 2
        video[0, frame, :, y:y + 65, x:x + 65] = subject
        if occlusion and 5 <= frame < 9:
            video[0, frame, :, y:y + 65, x:x + 65] = 42
        truth.append(queries[0, :, 1:] + np.array([frame * 3, frame * 2]))
    return video.astype(np.float32), queries, np.asarray(truth)


def validate_session(path, model, weights, causal):
    config = ort.SessionOptions()
    config.intra_op_num_threads = 2
    config.inter_op_num_threads = 1
    session = ort.InferenceSession(str(path), sess_options=config, providers=["CPUExecutionProvider"])
    report = {}
    for occlusion in (False, True):
        video, queries, truth = fixture(occlusion)
        started = time.monotonic()
        coords, confidence = session.run(None, {"video": video, "queries": queries})
        elapsed = time.monotonic() - started
        assert coords.shape == (1, FRAMES, POINTS, 2) and confidence.shape == (1, FRAMES, POINTS)
        assert np.all(np.isfinite(coords)) and np.all(np.isfinite(confidence)), "Non-finite tracker result"
        with torch.inference_mode():
            reference = model(torch.from_numpy(video), torch.from_numpy(queries))
        coord_delta = float(np.max(np.abs(coords - reference[0].numpy())))
        conf_delta = float(np.max(np.abs(confidence - reference[1].numpy())))
        if coord_delta > 1.0 or conf_delta > 0.10:
            raise RuntimeError(f"Export diverged from official PyTorch graph: {coord_delta=}, {conf_delta=}")
        errors = np.linalg.norm(coords[0] - truth, axis=-1)
        reappearance = errors[9:] if occlusion else errors[1:]
        rms = float(np.sqrt(np.mean(reappearance ** 2)))
        if weights and not occlusion and float(np.median(reappearance)) > 12.0:
            raise RuntimeError(f"Official tracker failed to follow the textured translation fixture: median {np.median(reappearance):.2f}px")
        report["occlusion" if occlusion else "translation"] = {
            "rms_pixels": rms,
            "median_pixels": float(np.median(reappearance)),
            "visibility_mean_after_occlusion": float(np.mean(confidence[0, 9:])),
            "onnx_max_coordinate_delta_pixels": coord_delta,
            "onnx_max_confidence_delta": conf_delta,
            "cpu_seconds": elapsed,
        }
    if causal:
        video, queries, _ = fixture()
        changed = video.copy()
        first_changed_frame = FRAMES // 2
        changed[:, first_changed_frame:] = 0
        original = session.run(None, {"video": video, "queries": queries})
        intervened = session.run(None, {"video": changed, "queries": queries})
        deltas = [float(np.max(np.abs(a[:, :first_changed_frame] - b[:, :first_changed_frame])))
                  for a, b in zip(original, intervened)]
        if deltas[0] > 0.05 or deltas[1] > 0.001:
            raise RuntimeError(f"Future frames affected causal tracking: {deltas}")
        report["future_frame_test"] = {"frames_checked": first_changed_frame,
                                       "coordinate_delta_pixels": deltas[0], "confidence_delta": deltas[1]}
    return report


def main():
    global FRAMES
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engine", choices=("cotracker3", "tapir", "tapir-standard", "tapir-online-boots"))
    parser.add_argument("--upstream", required=True, type=Path)
    parser.add_argument("--weights", type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--frames", type=int, choices=(16, 32), default=FRAMES)
    args = parser.parse_args()
    if args.frames != 16 and args.engine != "cotracker3":
        parser.error("the longer context graph is only validated for CoTracker3 Offline")
    if args.weights is None and os.environ.get("MOTIONSTUDIO_CONVERTER_SMOKE") != "1":
        parser.error("an official checkpoint is required to generate an app model")
    FRAMES = args.frames

    torch.set_num_threads(2)
    torch.manual_seed(24)
    sys.path.insert(0, str(args.upstream.resolve()))
    torch.onnx.register_custom_op_symbolic("aten::grid_sampler", grid_sample, OPSET)
    torch.onnx.register_custom_op_symbolic("aten::squeeze", squeeze, OPSET)
    torch.onnx.register_custom_op_symbolic("aten::randperm", ordered_queries, OPSET)
    model = (CoTracker(args.weights) if args.engine == "cotracker3" else TAPIR(args.weights, args.engine)).eval()
    video, queries, _ = fixture()
    args.out.mkdir(parents=True, exist_ok=True)
    variant = args.engine if FRAMES == 16 else f"{args.engine}-{FRAMES}"
    name = variant if args.weights else f"{variant}-smoke"
    path = args.out / f"{name}.onnx"
    with torch.inference_mode():
        torch.onnx.export(model, (torch.from_numpy(video), torch.from_numpy(queries)), str(path), dynamo=False,
                          opset_version=OPSET, input_names=["video", "queries"], output_names=["tracks", "confidence"])
    onnx.checker.check_model(str(path))
    report = validate_session(path, model, args.weights, args.engine == "tapir-online-boots")
    report["frames_per_window"] = FRAMES
    report["checkpoint_sha256"] = hashlib.file_digest(args.weights.open("rb"), "sha256").hexdigest() if args.weights else None
    report["model_bytes"] = path.stat().st_size
    report["peak_process_rss_bytes"] = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * (1 if sys.platform == "darwin" else 1024)
    (args.out / f"{name}.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
