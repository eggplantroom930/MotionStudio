#!/usr/bin/env python3
"""Check official model hashes and compare the app C++ bridge with CPU ONNX Runtime."""

import argparse
import ctypes as C
import hashlib
import json
from pathlib import Path
import re
import time
from urllib.request import urlretrieve

import numpy as np
import onnxruntime as ort
from PIL import Image

PLATES = "https://github.com/ankandrew/open-image-models/releases/download/assets/"
FACE = (
    "https://media.githubusercontent.com/media/opencv/opencv_zoo/48b10fa505aeb51fbd127fc60a5c660040e823b7"
    "/models/face_detection_yunet/face_detection_yunet_2023mar.onnx"
)
FACE_HASH = "8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4"
ROOT = Path(__file__).resolve().parents[2]


class Detection(C.Structure):
    _fields_ = [(key, C.c_float) for key in ("x1", "y1", "x2", "y2", "score")]


def models(face):
    # Read the app's catalog so CI always verifies the SHA that the user sees.
    swift = (ROOT / "MotionStudio/Tracking/PrivacyModel.swift").read_text()
    entries = re.findall(r'yolo\("([ts])", \d, (\d+), [\d_]+, "([a-f0-9]{64})"\)', swift)
    assert len(entries) == 6, "Six distinct official plate models are required"
    for size, edge, digest in entries:
        filename = f"yolo-v9-{size}-{edge}-license-plates-end2end.onnx"
        yield filename, PLATES + filename, digest, int(edge), 0
    if face:
        yield "face_detection_yunet_2023mar.onnx", FACE, FACE_HASH, 640, 1


def fetch(path, url, digest):
    if not path.exists():
        urlretrieve(url, path)
    with path.open("rb") as source:
        if hashlib.file_digest(source, "sha256").hexdigest() != digest:
            raise ValueError(f"Checkpoint SHA-256 mismatch: {path}")


def letterbox(frame, edge, family):
    ratio = edge / max(frame.size)
    width, height = [round(value * ratio) for value in frame.size]
    canvas = Image.new("RGB", (edge, edge), (114, 114, 114) if family == 0 else (0, 0, 0))
    canvas.paste(frame.resize((width, height), Image.Resampling.BILINEAR), ((edge - width) // 2, (edge - height) // 2))
    rgb = np.asarray(canvas, dtype=np.float32)
    if family:
        rgb = rgb[:, :, ::-1]
    return np.ascontiguousarray(rgb.transpose(2, 0, 1)[None] / (255.0 if family == 0 else 1.0))


def bridge(path):
    if path is None:
        return None
    lib = C.CDLL(str(path.resolve()))
    lib.ms_privacy_open.argtypes = (C.c_char_p, C.c_int32, C.c_int32)
    lib.ms_privacy_open.restype = C.c_void_p
    lib.ms_privacy_close.argtypes = (C.c_void_p,)
    lib.ms_privacy_close.restype = None
    lib.ms_privacy_run.argtypes = (C.c_void_p, C.POINTER(C.c_float), C.c_float, C.POINTER(Detection), C.c_size_t)
    lib.ms_privacy_run.restype = C.c_int32
    return lib


def face_reference(outputs, edge, threshold):
    rows = []
    for level, stride in enumerate((8, 16, 32)):
        columns = edge // stride
        scores = np.sqrt(np.clip(outputs[f"cls_{stride}"].reshape(-1), 0, 1) *
                         np.clip(outputs[f"obj_{stride}"].reshape(-1), 0, 1))
        boxes = outputs[f"bbox_{stride}"].reshape(-1, 4)
        for index in np.flatnonzero(scores >= threshold):
            left, top, log_width, log_height = boxes[index]
            x = (index % columns + left) * stride
            y = (index // columns + top) * stride
            w = np.exp(log_width) * stride / 2
            h = np.exp(log_height) * stride / 2
            rows.append((x - w, y - h, x + w, y + h, scores[index]))
    return np.asarray(rows, dtype=np.float32).reshape(-1, 5)


def validate(path, edge, family, lib, image):
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    options.inter_op_num_threads = 1
    start = time.monotonic()
    session = ort.InferenceSession(str(path), sess_options=options, providers=["CPUExecutionProvider"])
    load_seconds = time.monotonic() - start
    name = "images" if family == 0 else "input"
    actual_input = session.get_inputs()[0]
    assert actual_input.name == name and actual_input.shape == [1, 3, edge, edge] and actual_input.type == "tensor(float)"
    input_data = letterbox(image, edge, family)
    output_names = [output.name for output in session.get_outputs()]
    start = time.monotonic()
    raw = session.run(output_names, {name: input_data})
    first_seconds = time.monotonic() - start
    threshold = 0.15
    if family == 0:
        assert raw[0].ndim == 2 and raw[0].shape[1] == 7 and output_names == ["output0"]
        assert np.isfinite(raw[0]).all()
        picked = raw[0][(raw[0][:, 0] == 0) & (raw[0][:, 5] == 0) & (raw[0][:, 6] >= threshold)]
        reference = picked[:, [1, 2, 3, 4, 6]]
    else:
        reference = face_reference(dict(zip(output_names, raw)), edge, threshold)
    reference = reference[np.argsort(-reference[:, 4])][:512]
    result = {"size": path.stat().st_size, "input": actual_input.shape, "output": output_names, "detections_confidence_ge_0_15": len(reference),
              "load_seconds": load_seconds, "first_cpu_seconds": first_seconds}
    if lib is not None:
        assert not lib.ms_privacy_open(str(path).encode(), edge - 32, family), "Incorrect shape was accepted"
        session_ptr = lib.ms_privacy_open(str(path).encode(), edge, family)
        assert session_ptr, f"App bridge could not open {path}"
        try:
            output = (Detection * 512)()
            count = lib.ms_privacy_run(session_ptr, input_data.ctypes.data_as(C.POINTER(C.c_float)), threshold, output, 512)
            assert count == len(reference), f"Different detection count for {path}: {count} != {len(reference)}"
            bridge_rows = np.asarray([[row.x1, row.y1, row.x2, row.y2, row.score] for row in output[:count]], np.float32).reshape(-1, 5)
            np.testing.assert_allclose(bridge_rows, reference, atol=0.1, rtol=0.001)
        finally:
            lib.ms_privacy_close(session_ptr)
        result["native_matches_reference"] = True
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--image", type=Path, required=True)
    parser.add_argument("--native", type=Path)
    parser.add_argument("--with-face", action="store_true")
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    image = Image.open(args.image).convert("RGB")
    results = {}
    native = bridge(args.native)
    for filename, url, digest, edge, family in models(args.with_face):
        path = args.cache / filename
        fetch(path, url, digest)
        results[filename] = validate(path, edge, family, native, image)
    print(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()
