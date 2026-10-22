#!/bin/sh
# Does FFmpeg's own per-frame hash tool agree with a plain MD5 of the decoded s16 stream?
#
# It has to.  The audio half of the frame baseline (tests/golden/expected_frames.json) is
# produced by `framemd5` — FFmpeg's own tool, independent of our code — and the device side
# computes the same checksum itself over the decoded frame converted to s16.  Those two are
# only comparable if they hash the same bytes, and the decoded audio comes out of the
# decoder as `fltp`, not s16, so the comparison rests on this assumption.
#
# Measured 2026-10-22 on golden.mp4's first audio frame: framemd5's first hash is
# 7936c6147654492974e68e998a2446c5 and the MD5 of the first 2048 bytes of the s16le stream
# is the same.  Re-run this if that ever stops being true.
#
# Mono is what makes the layouts coincide — for one channel, planar and packed are the same
# bytes.  A stereo golden would need the plane layout pinned down before this held.

FF="${FF:-$HOME/cybuild/native/bin/ffmpeg}"
G="${G:-/mnt/e/GitHub/CYPlayer-HOS/tests/golden}"

[ -x "$FF" ] || { echo "no native ffmpeg at $FF"; exit 1; }

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

$FF -v quiet -i "$G/golden.mp4" -map 0:a:0 -f framemd5 "$W/a.md5"
$FF -v quiet -i "$G/golden.mp4" -map 0:a:0 -f s16le "$W/b.s16"

echo "--- framemd5, first three frames ---"
grep -v '^#' "$W/a.md5" | head -3
echo "--- md5 of the first 2048 bytes of the s16le stream (1024 samples x 2 bytes, mono) ---"
head -c 2048 "$W/b.s16" | md5sum
echo "--- md5 of bytes 2048..4096 (should match framemd5 line 2) ---"
tail -c +2049 "$W/b.s16" | head -c 2048 | md5sum
