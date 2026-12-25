#!/usr/bin/env python3
"""Fixtures for the HwDecode suite: hardware-decodable 4:2:0 H.264, plus the expected
frame metadata (pts_us / key / width / height) for the hardware runs.

Why a separate fixture instead of the golden ones: golden-h264.mp4 / golden-h265.mp4 were
encoded from lavfi's RGB testsrc, so FFmpeg's encoders chose yuv444p (High 4:4:4 Predictive)
and gbrp (HEVC Rext) — the platform video decoders only take 4:2:0, so those two streams
exercise the hardware-failure fallback, not the hardware path itself.  This script adds a
4:2:0 H.264 clip in the same 320x240 / 25 fps shape (100 frames, key every 25, no B-frames)
and records expectations for it and for the existing ladder-1080-h265.mp4 (HEVC Main, 4:2:0).

Run with the same PyAV venv as tests/ladder/gen.py:

    python tests/hw-decode/gen.py [--force]

The expectations come from the native FFmpeg decoder (PyAV), never from the device build:
pts_us uses the same av_rescale_q rounding the C side uses (stream time base -> 1/1000000).
"""
import json
import os
import sys

import av
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
RAW = os.path.join(HERE, "..", "..", "cyffmpeg", "src", "ohosTest", "resources", "rawfile")

W, H, FPS, FRAMES, GOP = 320, 240, 25, 100, 25
H264 = "hw-h264-420.mp4"
H265 = "hw-h265-420.mp4"
EXPECTED = "hw-expected.json"
FILES = [H264, H265]
# Frame 0 as RGBA, decoded by native FFmpeg (PyAV) — the software reference the HwPlayback
# screenshot case compares the hardware-rendered picture against (tolerance, not byte-exact:
# different decoder + different YUV->RGB matrix implementation).
REFS = {H264: "hw-ref-h264-frame0.bin", H265: "hw-ref-h265-frame0.bin"}


def frames():
    """Synthetic content: a drifting gradient with a moving bar, always 4:2:0."""
    y, x = np.mgrid[0:H, 0:W].astype(np.float32)
    for i in range(FRAMES):
        t = i / max(1, FRAMES - 1)
        r = (x / W * 255 * (0.6 + 0.4 * t)) % 256
        g = (y / H * 255) % 256
        b = ((x + y) / (W + H) * 255 * (0.6 + 0.4 * (1 - t))) % 256
        img = np.stack([r, g, b], axis=-1).astype(np.uint8)
        x0 = int((W - 16) * t)
        img[:, x0:x0 + 16, :] = 235
        yield av.VideoFrame.from_ndarray(img, format="rgb24").reformat(format="yuv420p")


def gen_h264(path: str) -> None:
    container = av.open(path, "w", format="mp4")
    stream = container.add_stream("libx264", rate=FPS)
    stream.width, stream.height = W, H
    stream.pix_fmt = "yuv420p"
    # bf=0 / keyint=25 / scenecut=0: no reordering, keyframes at 0, 25, 50, 75 — the same
    # shape as golden-h264.mp4, so frame indices map 1:1 to the expected list below.
    # slices=1 / threads=1: one NAL per frame.  Multi-slice frames (the default with 3
    # threads) hit a decoder quirk: every IDR after the first was silently dropped.
    stream.options = {"x264-params": f"slices=1:threads=1:bframes=0:keyint={GOP}:min-keyint={GOP}:scenecut=0",
                      "crf": "28", "preset": "veryfast"}
    for i, vf in enumerate(frames()):
        vf.pts = i
        for pkt in stream.encode(vf):
            container.mux(pkt)
    for pkt in stream.encode(None):
        container.mux(pkt)
    container.close()


def gen_h265(path: str) -> None:
    container = av.open(path, "w", format="mp4")
    stream = container.add_stream("libx265", rate=FPS)
    stream.width, stream.height = W, H
    stream.pix_fmt = "yuv420p"
    # No B-frames and closed GOP of 25: presentation order == decode order here, which is
    # the same shape as the H.264 fixture beside it.
    # x265 parameters must go through x265-params (option names like bframes/keyint are not
    # AVOptions of the libx265 wrapper; PyAV silently ignores them otherwise).
    stream.options = {"x265-params": f"bframes=0:keyint={GOP}:min-keyint={GOP}:scenecut=0:log-level=error",
                      "preset": "veryfast", "crf": "30"}
    for i, vf in enumerate(frames()):
        vf.pts = i
        for pkt in stream.encode(vf):
            container.mux(pkt)
    for pkt in stream.encode(None):
        container.mux(pkt)
    container.close()


def expected(path: str):
    """Decode with native FFmpeg and record only the fields the hardware path reports."""
    c = av.open(path)
    s = c.streams.video[0]
    tb = s.time_base
    out = []
    for pkt in c.demux(s):
        for f in pkt.decode():
            # av_rescale_q(pts, tb, 1/1000000), round half away from zero (positive pts here).
            pts_us = 0 if f.pts is None else (f.pts * 1000000 + tb.den // 2) // tb.den
            out.append({"n": len(out), "pts_us": pts_us,
                        "key": 1 if f.key_frame else 0,
                        "width": f.width, "height": f.height})
    c.close()
    return out


def ref_frame0(path: str, out: str) -> None:
    c = av.open(path)
    for frame in c.decode(video=0):
        arr = frame.to_ndarray(format="rgba")
        arr.tofile(out)
        print(f"{os.path.basename(out)}  {arr.shape[1]}x{arr.shape[0]} rgba, {os.path.getsize(out)} bytes")
        break
    c.close()


def main() -> None:
    force = "--force" in sys.argv
    os.makedirs(RAW, exist_ok=True)
    h264 = os.path.join(RAW, H264)
    if force or not os.path.exists(h264):
        gen_h264(h264)
        print(f"{H264}  {os.path.getsize(h264)} bytes")
    h265 = os.path.join(RAW, H265)
    if force or not os.path.exists(h265):
        gen_h265(h265)
        print(f"{H265}  {os.path.getsize(h265)} bytes")
    doc = {"version": 1, "files": []}
    for name in FILES:
        path = os.path.join(RAW, name)
        if not os.path.exists(path):
            raise SystemExit(f"missing fixture {name} (run tests/ladder/gen.py for the ladder)")
        fr = expected(path)
        doc["files"].append({"file": name, "stream_index": 0, "frames": fr})
        print(f"{name}: {len(fr)} frames, keys at "
              f"{[f['n'] for f in fr if f['key']][:10]}")
        ref = os.path.join(RAW, REFS[name])
        if force or not os.path.exists(ref):
            ref_frame0(path, ref)
    out = os.path.join(RAW, EXPECTED)
    with open(out, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, separators=(",", ":"))
    print(f"wrote {EXPECTED} ({os.path.getsize(out)} bytes)")


if __name__ == "__main__":
    main()