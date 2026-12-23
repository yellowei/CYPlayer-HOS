#!/usr/bin/env python3
"""The 1.5 codec-ladder fixtures: 4 s / 24 fps at 1080p and 4K, H.265 / VP9 / AV1.

These are the inputs of ohosTest's CodecLadder suite (the decode-rate record).  The
clips are synthetic on purpose — a drifting gradient plus two moving bars, so no
frame is static and no encoder can cheat — and small enough to ride in the test HAP
(the six files together are ~1.7 MB).

Redo a fixture only when the measurement's inputs must change: the numbers in
docs/integration.md are tied to THIS content, so a regeneration means re-running the
suite and updating the table.

    python3 -m venv .venv && .venv/bin/pip install av numpy
    .venv/bin/python tests/ladder/gen.py

Encoders come from the PyAV wheel (FFmpeg 8 build: libx265 / libvpx-vp9 / libsvtav1);
no system FFmpeg on this machine carries VP9 or AV1 encoders.
"""
import os
import sys

import av
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "..", "cyplayer", "src", "ohosTest", "resources", "rawfile")

FPS, SECONDS = 24, 4
# (label, codec, options, pixel format) — the pixel format is the encoder's input format;
# the 10-bit AV1 rung is the one that proves dav1d's 16-bit path, because HDR AV1 is 10-bit
# in the wild and an 8-bit-only build would look green while failing every real HDR file.
CASES = [
    ("h265", "libx265", {"crf": "30", "preset": "ultrafast"}, "yuv420p"),
    ("vp9", "libvpx-vp9", {"crf": "36", "b": "0", "deadline": "realtime", "cpu-used": "8"}, "yuv420p"),
    ("av1", "libsvtav1", {"crf": "42", "preset": "12"}, "yuv420p"),
    ("av1-10bit", "libsvtav1", {"crf": "42", "preset": "12"}, "yuv420p10le"),
]


def frame(w: int, h: int, i: int, n: int) -> np.ndarray:
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    t = i / max(1, n - 1)
    r = (x / w * 255 * (0.6 + 0.4 * t)) % 256
    g = (y / h * 255) % 256
    b = ((x + y) / (w + h) * 255 * (0.6 + 0.4 * (1 - t))) % 256
    img = np.stack([r, g, b], axis=-1).astype(np.uint8)
    bar = max(8, w // 40)
    x0 = int((w - bar) * t)
    img[:, x0:x0 + bar, :] = 235
    y0 = int((h - bar) * (1 - t))
    img[y0:y0 + bar, :, :] = 16
    return img


def encode(path: str, codec: str, w: int, h: int, options: dict, pix_fmt: str) -> None:
    container = av.open(path, "w", format="mp4")
    stream = container.add_stream(codec, rate=FPS)
    stream.width, stream.height = w, h
    stream.pix_fmt = pix_fmt
    stream.options = options
    n = FPS * SECONDS
    for i in range(n):
        vf = av.VideoFrame.from_ndarray(frame(w, h, i, n), format="rgb24")
        if vf.format.name != pix_fmt:
            vf = vf.reformat(format=pix_fmt)
        vf.pts = i
        for pkt in stream.encode(vf):
            container.mux(pkt)
    for pkt in stream.encode(None):
        container.mux(pkt)
    container.close()


def main() -> None:
    os.makedirs(OUT, exist_ok=True)
    only = sys.argv[1] if len(sys.argv) > 1 else None
    if only == "60":
        gen_60()
        return
    for label, w, h in (("1080", 1920, 1080), ("4k", 3840, 2160)):
        for name, codec, opts, pix_fmt in CASES:
            if only and only not in f"{label}-{name}":
                continue
            path = os.path.join(OUT, f"ladder-{label}-{name}.mp4")
            encode(path, codec, w, h, opts, pix_fmt)
            print(f"{os.path.basename(path)}  {os.path.getsize(path) / 1048576:.2f} MB")


# --- fix-4k-hevc-playback 4.1: the 4K60 HEVC Main rung -------------------------------------
# 4 s at 59.94 fps (60000/1001, 240 frames), the frame rate the FTP sample proved the
# single-thread path cannot carry.  Deliberate differences from the 24 fps rungs:
#   - preset medium + bframes=4 (NOT ultrafast): ultrafast has bframes=0, i.e. every picture
#     is a reference — AVDISCARD_NONREF would shed nothing and the D3 degradation test could
#     never recover.  The B-pyramid leaves enough non-reference leaves to shed.
#   - crf 26 (not 30): more detail/bitrate so ONE thread decodes clearly below 59.94 fps
#     (the pre-fix miss) while 4 frame threads clear it with headroom.
# Written to BOTH test modules' rawfile dirs (the split keeps two copies of the ladder).
OUT60 = [
    OUT,
    os.path.join(HERE, "..", "..", "cyffmpeg", "src", "ohosTest", "resources", "rawfile"),
]


def gen_60() -> None:
    from fractions import Fraction

    rate = Fraction(60000, 1001)
    n = 240                      # 4.004 s — the ladder's 4 s shape at 59.94 fps
    w, h = 3840, 2160
    opts = {"crf": "26", "preset": "medium", "bframes": "4"}
    for out in OUT60:
        os.makedirs(out, exist_ok=True)
        path = os.path.join(out, "ladder-4k-h265-60.mp4")
        container = av.open(path, "w", format="mp4")
        stream = container.add_stream("libx265", rate=rate)
        stream.width, stream.height = w, h
        stream.pix_fmt = "yuv420p"      # 8-bit -> HEVC Main
        stream.options = opts
        for i in range(n):
            vf = av.VideoFrame.from_ndarray(frame(w, h, i, n), format="rgb24")
            vf = vf.reformat(format="yuv420p")
            vf.pts = i
            for pkt in stream.encode(vf):
                container.mux(pkt)
        for pkt in stream.encode(None):
            container.mux(pkt)
        container.close()
        print(f"{path}  {os.path.getsize(path) / 1048576:.2f} MB")


if __name__ == "__main__":
    main()
