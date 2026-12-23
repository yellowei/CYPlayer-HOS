#!/usr/bin/env python3
"""Trim the real-footage 4K60 HEVC bed source to its first ~10 s, STREAM COPY (no re-encode).

Input : scratch/bbb-4k60-hevc-full.mp4  (Big Buck Bunny, (c) Blender Foundation, CC-BY 3.0;
        the PlayReady clear test stream: HEVC Main10 3840x2160 60fps ~24 Mbps, ~328 MB)
Output: tests/beds/media/bbb-4k60-hevc.mp4 (~49 MB — COMMITTED: test resources <=100 MB
        live in git, 2026-12-23 rule; this script regenerates it via get-media.ps1 -Force)

The point is REAL encoder output (real motion, real B-pyramid, real bitrate) at the class
the consumer FTP sample proved single-thread cannot carry — the synthetic ladder rung stays
the deterministic regression, this is the real-world smoke.  Cutting at ~10 s keeps the
original packets; the tail may end mid-GOP, which a player must tolerate anyway.

    scratch/ladder/venv/Scripts/python.exe tests/beds/trim4k60.py
"""
import os
import sys

import av

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
SRC = os.path.join(REPO, "scratch", "bbb-4k60-hevc-full.mp4")
DST = os.path.join(HERE, "media", "bbb-4k60-hevc.mp4")
SECONDS = 10.0


def main() -> None:
    if not os.path.exists(SRC):
        sys.exit(f"missing {SRC} — run tests/beds/get-media.ps1 first")
    inp = av.open(SRC)
    v = next(s for s in inp.streams if s.type == "video")
    print(f"input: {v.codec_context.name} profile={v.codec_context.profile} "
          f"{v.codec_context.width}x{v.codec_context.height} rate={v.average_rate} "
          f"pix={v.codec_context.pix_fmt} duration={float(inp.duration) / 1e6:.1f}s")
    os.makedirs(os.path.dirname(DST), exist_ok=True)
    out = av.open(DST, "w", format="mp4")
    mapping = {}
    for s in inp.streams:
        if s.type in ("video", "audio"):
            mapping[s.index] = out.add_stream_from_template(s)
    for pkt in inp.demux():
        if pkt.stream_index not in mapping:
            continue
        if pkt.pts is None:
            continue
        if float(pkt.pts * pkt.time_base) > SECONDS:
            break
        pkt.stream = mapping[pkt.stream_index]
        out.mux(pkt)
    out.close()
    inp.close()
    chk = av.open(DST)
    cv = next(s for s in chk.streams if s.type == "video")
    print(f"output: {os.path.getsize(DST) / 1048576:.1f} MB, "
          f"{cv.codec_context.width}x{cv.codec_context.height} rate={cv.average_rate} "
          f"duration={float(chk.duration) / 1e6:.2f}s")
    chk.close()


if __name__ == "__main__":
    main()