#!/usr/bin/env python3
"""Rebuild the V2 rotation and scale benchmark clip using Pillow and FFmpeg."""
import math
import random
import subprocess
from pathlib import Path

from PIL import Image

width, height = 320, 208
patch_width, patch_height = 92, 76
rng = random.Random(116)
tile = Image.new("RGB", (23, 19))
tile.putdata([(value, min(255, value + 20), max(0, value - 22))
              for value in (rng.randrange(35, 237) for _ in range(23 * 19))])
patch = tile.resize((patch_width, patch_height), Image.Resampling.NEAREST).convert("RGBA")
frames = bytearray()
occluded_frames = bytearray()

for index in range(26):
    center_x = 122 + index * 1.35
    center_y = 88 + index * 0.73
    scale = 1 + index * 0.009
    angle = math.radians(index * 0.72)
    cosine = math.cos(angle) / scale
    sine = math.sin(angle) / scale
    inverse = (
        cosine, sine, patch_width / 2 - cosine * center_x - sine * center_y,
        -sine, cosine, patch_height / 2 + sine * center_x - cosine * center_y,
    )
    background = Image.new("RGBA", (width, height), (24, 33, 43, 255))
    foreground = patch.transform((width, height), Image.Transform.AFFINE, inverse, Image.Resampling.BILINEAR)
    frame = Image.alpha_composite(background, foreground).convert("RGB").tobytes()
    frames.extend(frame)
    occluded_frames.extend(background.convert("RGB").tobytes() if 13 <= index < 16 else frame)

fixtures = Path(__file__).resolve().parents[1] / "MotionStudioTests" / "Fixtures"
for name, data in [("opencv-motion", frames), ("opencv-occlusion", occluded_frames)]:
    subprocess.run([
        "ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pixel_format", "rgb24",
        "-video_size", f"{width}x{height}", "-framerate", "30", "-i", "pipe:0",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-bf", "0", "-crf", "17", "-an",
        "-movflags", "+faststart", str(fixtures / f"{name}.mp4"),
    ], input=data, check=True)
