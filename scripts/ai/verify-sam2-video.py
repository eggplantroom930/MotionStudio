#!/usr/bin/env python3
"""Validate a pinned SAM 2.1 video checkpoint using the upstream CPU predictor."""

import argparse
from collections import deque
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


def test_onnx_video(models, directory, expected):
    import onnxruntime as ort

    options = ort.SessionOptions()
    options.intra_op_num_threads = 4
    options.enable_cpu_mem_arena = False

    def session(component):
        return ort.InferenceSession(str(models / f"sam2.1_hiera_tiny.{component}.onnx"), options,
                                    providers=["CPUExecutionProvider"])

    parameter_outputs = session("parameters").run(None, {"dummpy_input": np.zeros(1, dtype=np.float32)})
    temporal_position, no_memory, *_ = parameter_outputs
    encoder, decoder, memory_encoder, attention = [session(name) for name in
                                                    ("encoder", "decoder", "memoryencoder", "memoryattention")]
    edge = 1024
    h, w = expected[0].shape
    y, x = np.where(expected[0])
    seed_box = np.array([[[x.min() * edge / w, y.min() * edge / h],
                          [(x.max() + 1) * edge / w, (y.max() + 1) * edge / h]]], dtype=np.float32)
    mean = np.array([0.485, 0.456, 0.406], dtype=np.float32)
    std = np.array([0.229, 0.224, 0.225], dtype=np.float32)
    empty_mask = np.zeros((1, 1, edge // 4, edge // 4), dtype=np.float32)
    has_mask = np.zeros(1, dtype=np.float32)
    rolling_memory = deque(maxlen=len(temporal_position) - 1)
    seed_memory = None
    scores = {}

    def sequence(tensor):
        return tensor.reshape(1, tensor.shape[1], -1).transpose(2, 0, 1)

    for index, target in enumerate(expected):
        with Image.open(directory / f"{index:04d}.jpg") as frame:
            pixels = np.asarray(frame.resize((edge, edge), Image.Resampling.BILINEAR), dtype=np.float32)
        image = ((pixels / 255 - mean) / std).transpose(2, 0, 1)[None]
        high_0, high_1, vision, positions = encoder.run(None, {"image": image})
        if seed_memory is None:
            conditioned = vision + no_memory.reshape(1, 256, 1, 1)
            points, labels = seed_box, np.array([[2, 3]], dtype=np.float32)
        else:
            history = [seed_memory, *rolling_memory]
            ages = [index - previous for previous, *_ in history]
            position_slots = [len(temporal_position) - 1, *(age - 1 for age in ages[1:])]
            conditioned, = attention.run(None, {
                "cur_vision_feat": vision, "cur_vision_pos_embed": positions,
                "maskmem_features": np.concatenate([entry[1] for entry in history]),
                "maskmem_pos_enc": np.concatenate([entry[2] + temporal_position[slot]
                                                    for entry, slot in zip(history, position_slots)]),
                "objmem_ptrs": np.stack([entry[3] for entry in history]),
                "objmem_pos_indice": np.asarray(ages, dtype=np.float32),
                "num_frames": np.array([len(expected)], dtype=np.float32),
            })
            points, labels = np.zeros((1, 1, 2), dtype=np.float32), -np.ones((1, 1), dtype=np.float32)
        _, logits, pointer, certainty = decoder.run(None, {
            "cur_vision_feat": conditioned, "high_res_feats_0": high_0, "high_res_feats_1": high_1,
            "point_coords": points, "point_labels": labels, "mask_input": empty_mask, "has_mask_input": has_mask,
        })
        memory, memory_pos = memory_encoder.run(None, {"cur_vision_feat": vision, "high_res_masks": logits,
                                                         "object_score_logits": certainty})
        prediction = np.asarray(Image.fromarray(logits[0, 0]).resize((w, h), Image.Resampling.BILINEAR)) > 0
        scores[index] = float(np.logical_and(prediction, target).sum() / np.logical_or(prediction, target).sum())
        entry = (index, sequence(memory), sequence(memory_pos), pointer)
        if seed_memory is None:
            seed_memory = entry
        else:
            rolling_memory.append(entry)
    return scores


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--weights", type=Path, required=True)
    parser.add_argument("--onnx-directory", type=Path)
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
        if args.onnx_directory:
            started = perf_counter()
            onnx_scores = test_onnx_video(args.onnx_directory, directory, expected)
            onnx_elapsed = perf_counter() - started

    if sorted(scores) != list(range(len(expected))):
        raise RuntimeError(f"Missing video frames: {scores}")
    propagated = [scores[index] for index in range(1, len(scores))]
    if min(propagated) < 0.60 or float(np.median(propagated)) < 0.75:
        raise RuntimeError(f"SAM 2.1 failed the moving-mask video fixture: {scores}")
    report = {
        "checkpoint_sha256": checkpoint_hash,
        "backend": "official SAM 2.1 Tiny PyTorch CPU video predictor",
        "frame_iou": scores,
        "median_propagated_iou": float(np.median(propagated)),
        "cpu_seconds": elapsed,
        "peak_rss_bytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * (1 if sys.platform == "darwin" else 1024),
    }
    if args.onnx_directory:
        median_onnx = float(np.median(list(onnx_scores.values())[1:]))
        if min(onnx_scores.values()) < 0.60 or median_onnx < 0.75:
            raise RuntimeError(f"SAM 2.1 ONNX graphs did not propagate the moving mask: {onnx_scores}")
        report["onnx_cpu"] = {"frame_iou": onnx_scores, "median_propagated_iou": median_onnx, "cpu_seconds": onnx_elapsed}
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
