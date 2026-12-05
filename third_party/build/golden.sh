#!/bin/sh
# Golden files for task 2.1's smoke test — one mp4, one mkv, one HLS, each carrying
# multiple video streams, multiple audio tracks and a subtitle track, because that is
# exactly what 2.1 has to enumerate.  Every track gets a language tag: an enumeration
# test where the tracks are indistinguishable tests nothing.
#
# Runs in WSL against the NATIVE build (~/cybuild — the libx264/libx265 rebuild of the same
# source and flags, see native-x26x.sh; ~/cybuild/native is the older no-external-libs
# install and cannot encode the two task-2.3 fixtures), not the OHOS cross build —
# the native one is the independent reference.  If the golden snapshot came from our own
# device build the test could only catch regressions, never wrongness.
#
# Content is synthesised (lavfi testsrc/testsrc2, sine at two frequencies) so it is
# specified rather than found.  The three original files' encoders are all FFmpeg's own — mpeg4, aac, mov_text,
# ass, webvtt — so no external library is pulled in and the asm-disabled reference build
# is good enough (asm costs speed here, not correctness).  The two task-2.3 fixtures are the
# exception and say so at their point of use: FFmpeg has no native h264/h265 encoder, so
# those two go through libx264/libx265 — GPL on the reference-tool side is fine (D12 keeps
# the shipped cross build LGPL), and the fixtures are committed once, so encoder
# determinism never touches the baseline.
#
# 8 SECONDS, and that number is a requirement, not a taste: 2.1's snapshot tests are happy
# at 2 s, but 2.2's is "decode the first 100 frames and match the baseline" — at 25 fps a
# 2-second source gives 50 frames per video stream, so the 100 would have quietly become
# "however many there are".  8 s gives 200 frames per video stream and ~345 per audio
# stream, so 100 is a real cap on both.  It is also long enough for the buffer window to
# actually overflow, which the 2-second version could not do.
#
# The golden is the stream-info snapshot in tests/golden/expected.md, NOT file hashes:
# mp4 and mkv embed a creation timestamp, so the bytes are not reproducible.

set -e

FF="${FF:-$HOME/cybuild/bin/ffmpeg}"
OUT="${OUT:-/mnt/e/GitHub/CYPlayer-HOS/tests/golden}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

[ -x "$FF" ] || { echo "no native ffmpeg at $FF (build it first)"; exit 1; }
mkdir -p "$OUT"

# --- sources: two distinct videos, two distinct audio tracks --------------------------
# testsrc vs testsrc2 so the two video streams differ in content, not just in metadata.
# 440 Hz vs 880 Hz so the two audio tracks differ in a way a listener can verify.
#
# -cpuflags 0 IS LOAD-BEARING HERE, measured 2026-12-02.  With the SIMD paths on, this
# build's rgb24 -> yuv420p conversion corrupts CHROMA: the committed goldens carried luma
# at 52 dB and chroma at 6-7 dB against the authored pattern, which is the magenta/green
# banding the demo showed (YUV-space measurement, no RGB conversion in the loop).  The
# encoder is innocent — fed pre-converted planes it round-trips at 49.7 dB, and the raw
# decode is bit-identical either way — so the corruption happens on the way IN, and the
# C path converts correctly (rendered and compared: clean bars).  Anything that regenerates
# these files must keep this flag, or the fixtures silently go back to corrupt chroma.
$FF -y -cpuflags 0 -f lavfi -i "testsrc=s=320x240:r=25:d=8" -c:v mpeg4 "$WORK/v0.mp4" >/dev/null
$FF -y -cpuflags 0 -f lavfi -i "testsrc2=s=320x240:r=25:d=8" -c:v mpeg4 "$WORK/v1.mp4" >/dev/null
$FF -y -f lavfi -i "sine=frequency=440:duration=8" -c:a aac "$WORK/a0.m4a" >/dev/null
$FF -y -f lavfi -i "sine=frequency=880:duration=8" -c:a aac "$WORK/a1.m4a" >/dev/null

# --- subtitles: three forms, same three lines, at known timestamps --------------------
# The text is the checkable part: if the reader reports these strings at these times,
# the subtitle path works end to end.  Each format carries the same three cues.
cat > "$WORK/sub.srt" <<'EOF'
1
00:00:00,500 --> 00:00:02,000
GOLDEN-CUE-ONE

2
00:00:02,500 --> 00:00:04,000
GOLDEN-CUE-TWO

3
00:00:04,500 --> 00:00:06,000
GOLDEN-CUE-THREE

4
00:00:06,500 --> 00:00:08,000
GOLDEN-CUE-FOUR
EOF

# .ass carries an explicit style, which is what the ASS style-stripping requirement
# (player-core-ffmpeg) needs something to strip.
cat > "$WORK/sub.ass" <<'EOF'
[Script Info]
Title: CYPlayer golden
ScriptType: v4.00+
PlayResX: 384
PlayResY: 288

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Golden,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,2,10,10,10,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:00.50,0:00:02.00,Golden,,0,0,0,,GOLDEN-CUE-ONE
Dialogue: 0,0:00:02.50,0:00:04.00,Golden,,0,0,0,,{\b1}GOLDEN-CUE-TWO{\b0}
Dialogue: 0,0:00:04.50,0:00:06.00,Golden,,0,0,0,,GOLDEN-CUE-THREE
Dialogue: 0,0:00:06.50,0:00:08.00,Golden,,0,0,0,,GOLDEN-CUE-FOUR
EOF

# HLS subtitles must be WebVTT — that is the only subtitle codec the HLS spec carries.
cat > "$WORK/sub.vtt" <<'EOF'
WEBVTT

00:00:00.500 --> 00:00:02.000
GOLDEN-CUE-ONE

00:00:02.500 --> 00:00:04.000
GOLDEN-CUE-TWO

00:00:04.500 --> 00:00:06.000
GOLDEN-CUE-THREE

00:00:06.500 --> 00:00:08.000
GOLDEN-CUE-FOUR
EOF

# --- golden.mp4: 2 video + 2 audio + 1 subtitle (mov_text) ----------------------------
$FF -y \
  -i "$WORK/v0.mp4" -i "$WORK/v1.mp4" -i "$WORK/a0.m4a" -i "$WORK/a1.m4a" -i "$WORK/sub.srt" \
  -map 0:v -map 1:v -map 2:a -map 3:a -map 4 \
  -c:v copy -c:a copy -c:s mov_text \
  -metadata:s:v:0 language=eng -metadata:s:v:1 language=fra \
  -metadata:s:a:0 language=eng -metadata:s:a:1 language=spa \
  -metadata:s:s:0 language=fra \
  "$OUT/golden.mp4" >/dev/null

# --- golden.mkv: same shape, subtitle as ass (the container's native subtitle) --------
$FF -y \
  -i "$WORK/v0.mp4" -i "$WORK/v1.mp4" -i "$WORK/a0.m4a" -i "$WORK/a1.m4a" -i "$WORK/sub.ass" \
  -map 0:v -map 1:v -map 2:a -map 3:a -map 4 \
  -c:v copy -c:a copy -c:s ass \
  -metadata:s:v:0 language=eng -metadata:s:v:1 language=fra \
  -metadata:s:a:0 language=eng -metadata:s:a:1 language=spa \
  -metadata:s:s:0 language=fra \
  "$OUT/golden.mkv" >/dev/null

# --- golden.m3u8: 2 variants + 2 audio renditions + 1 subtitle rendition --------------
# The HLS shape of "multiple streams" is variant streams, so the two encodes at different
# bitrates ARE the multi-bitrate case; the audio groups and the subtitle group are the
# renditions.  fMP4 segments, because that is the container HLS carries multiple tracks in.
# var_stream_map grammar, read off hlsenc.c's own parser (not recalled): variants are
# space-separated, keyvals within a variant are comma-separated, and the group keys are the
# FULL words agroup: / sgroup: / language: — the short ag:/sg: forms do not exist and the
# parser rejects them.  v:/a:/s: take a numeric index into the output streams.
# So: two video variants sharing one audio group, plus an audio-only rendition in that
# group, plus a subtitle-only rendition in its own group.  That is HLS's shape of
# "multi-bitrate + alternate audio + subtitles", which is what 2.1 must enumerate.
# One source, two filter-graph outputs: a real HLS ladder is the SAME content at two
# bitrates, so the two rungs have to be two distinct output streams — which the filter
# graph makes possible.
#
# Three HLS muxer facts, all read off hlsenc.c or measured, none of them guessable:
#   1. The group keys are the FULL words — agroup: / sgroup: / language:.  The short
#      ag:/sg: forms do not exist and the parser rejects them (hlsenc.c:2099-2128).
#   2. No output stream may be referenced by two variant definitions — it compares stream
#      POINTERS ("Same elementary stream found more than once", hlsenc.c:2146).  So the
#      audio cannot be shared between the two rungs; each rung carries its own.
#   3. A subtitle cannot be a variant of its own — a subtitle-only variant gets no streams
#      and the sub-muxer answers "No streams to mux", for fMP4 AND for mpegts.  It has to
#      ride inside a variant, and then it inherits that variant's language.  So the subtitle
#      here is eng, not the fra the other two files carry — that is the muxer's limit, not
#      sloppiness.
# Every output stream must be accounted for in the map, or ffmpeg muxes it straight into
# the top-level output and fails.
mkdir -p "$WORK/hls"
# -cpuflags 0 for the same reason as the two mp4 sources above: this build's SIMD rgb24 ->
# yuv420p corrupts chroma, and both scale filters in the graph land in yuv420p.  Measured on
# the pre-fix files: luma 53 dB, chroma 4.9 dB.
$FF -y -cpuflags 0 -f lavfi -i "testsrc=s=320x240:r=25:d=8" -f lavfi -i "sine=frequency=440:duration=8" \
  -f lavfi -i "sine=frequency=880:duration=8" -i "$WORK/sub.vtt" \
  -filter_complex "[0:v]scale=160:120,setsar=1[vlow];[0:v]scale=320:240,setsar=1[vhigh]" \
  -map "[vlow]" -map "[vhigh]" -map 1:a -map 2:a -map 3 \
  -c:v mpeg4 -b:v:0 200k -b:v:1 600k -c:a aac -c:s webvtt \
  -var_stream_map "v:0,a:0,s:0,name:low,agroup:aud,sgroup:sub,language:eng \
v:1,a:1,name:high,agroup:aud,language:spa" \
  -master_pl_name golden.m3u8 -f hls -hls_segment_type fmp4 \
  -hls_time 2 -hls_list_size 0 \
  -hls_flags independent_segments "$WORK/hls/%v.m3u8" >/dev/null
mkdir -p "$OUT/golden-hls"
cp "$WORK/hls/golden.m3u8" "$OUT/golden-hls/" 2>/dev/null || true
cp "$WORK/hls"/*.m3u8 "$WORK/hls"/*.m4s "$WORK/hls"/*.mp4 "$OUT/golden-hls/" 2>/dev/null || true
cp "$WORK/hls"/* "$OUT/golden-hls/" 2>/dev/null || true

# --- listfixture.mkv: the list stage's 45 s fixture, task 4.1 -------------------------
# 45 s because the buffer window has to stay full for the whole list run (the RSS ceiling
# reads a steady state; at 8 s the startup burst drains and the signal sits below the drift
# — measured 2026-10-31).  mpeg4+aac so it shares the golden.mp4 encode path.
#
# -cpuflags 0 IS LOAD-BEARING, the same way it is for the two sources above.  The copy this
# replaced was made on 2026-10-31 without the flag, before 2026-12-02 found the corruption:
# its chroma sat at U/V means of 220/219 (a correct testsrc is 128/124), i.e. the magenta
# banding the DEL-AL20 demo showed.  Nobody noticed because the list stage measures RSS and
# FDs, never the picture — on 2026-12-05 the test page's own screen was magenta and the
# player was blamed first; a host ffmpeg decode of the committed fixture reproduced it
# byte for byte.  Keep the flag or the fixture silently goes back to corrupt chroma.
$FF -y -cpuflags 0 -f lavfi -i "testsrc=s=320x240:r=25:d=45" -f lavfi -i "sine=frequency=440:duration=45" \
  -map 0:v -map 1:a -c:v mpeg4 -c:a aac "$OUT/listfixture.mkv" >/dev/null

# --- golden-h264.mp4 / golden-h265.mp4: task 2.3's fixtures ----------------------------
# One video + one audio stream each: these files exist for the DECODER path, not for
# enumeration, so they stay single-stream (the 2.1 snapshot scope stays the three originals).
# testsrc at the same size/rate as the existing sources, 8 s, so the frame count matches the
# baseline's scale.
#
# -bf 0: no B-frames, so decode order == display order — the property golden-frames.sh's
# header states for the whole set.  -g 25 -sc_threshold 0: a deterministic keyframe pattern
# (frames 0, 25, ... , 175 — eight of them), because the window policy needs key frames at
# known positions and scene-cut detection would make the pattern content-dependent.
#
# libx264/libx265 are the reference TOOL's encoders — the only way, FFmpeg has no native
# h264/h265 encoder — and GPL on the tool side is fine (D12).  The fixtures are committed
# once; the baseline is the reference DECODER's output on the committed fixture, so which
# encoder made the fixture never touches the baseline's determinism.
$FF -y -f lavfi -i "testsrc=s=320x240:r=25:d=8" -f lavfi -i "sine=frequency=440:duration=8" \
  -map 0:v -map 1:a -c:v libx264 -bf 0 -g 25 -sc_threshold 0 -c:a aac "$OUT/golden-h264.mp4" >/dev/null
$FF -y -f lavfi -i "testsrc=s=320x240:r=25:d=8" -f lavfi -i "sine=frequency=440:duration=8" \
  -map 0:v -map 1:a -c:v libx265 -bf 0 -g 25 -sc_threshold 0 -c:a aac "$OUT/golden-h265.mp4" >/dev/null

echo "=== written ==="
ls -la "$OUT" "$OUT/golden-hls"
