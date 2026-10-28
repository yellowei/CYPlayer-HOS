#!/bin/sh
# Golden fixture for task 2.9 — a MULTI-subtitle-track source, which none of the three
# originals are (each carries exactly one subtitle track).  The spec's 多字幕轨切换 scenario
# and this task's verification ("golden-file 测试多字幕轨片源输出解析后事件序列快照") both
# need two tracks to switch between, so the fixture is new rather than an edit to golden.mkv:
# 2.1's committed baseline is a snapshot of THAT file, and growing it by a stream would
# rewrite a finished task's ground truth for a new task's convenience.
#
# Runs in WSL against the NATIVE build (same rule as golden.sh — the reference tool is a
# different binary from the thing under test, so the baseline can catch wrongness and not
# only regressions).
#
# MKV, because it is the container that carries multiple subtitle tracks natively (the HLS
# golden cannot — design D15: an EXT-X-MEDIA subtitle rendition is playlist structure, not a
# stream; the mp4 golden has one mov_text track and golden.sh's shape is 2.1's baseline).
#
# Two ASS tracks (fra + spa), same four cue windows as the other goldens, DIFFERENT text per
# track — a track switch has to be observable, and two tracks with identical text would test
# the plumbing and nothing else.  The style-command stripping requirement gets real work here:
# the fra track's cue TWO carries {\b1}...{\b0} (the same shape golden.sh's sub.ass planted),
# and the spa track's cue THREE carries {\pos(192,240)} plus a \N line break — override codes
# and an escape, the two things the spec says SHALL be stripped.
#
# The baseline is the AUTHORED stripped text (tests/golden/expected_subs.json + the section in
# expected.md), written from what the reference decoder MEASURES on this fixture, not from
# what the decoder is assumed to do — the same discipline golden-snapshot.sh states for the
# stream snapshot.  Regenerate the fixture, then re-measure, then reconcile by hand.
#
# Cue windows are the goldens' (0.5-2.0, 2.5-4.0, 4.5-6.0, 6.5-8.0) so the seek-alignment
# positions are shared across tracks: 1.0 s lands in cue ONE, 3.0 in TWO, 5.0 in THREE, 7.0 in
# FOUR, on both tracks.  That is what makes "seek 后事件与新位置对齐" checkable per track.

set -e

FF="${FF:-$HOME/cybuild/bin/ffmpeg}"
OUT="${OUT:-/mnt/e/GitHub/CYPlayer-HOS/tests/golden}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

[ -x "$FF" ] || { echo "no native ffmpeg at $FF (build it first)"; exit 1; }
mkdir -p "$OUT"

# --- media tracks: one video, one audio, so the subtitle tracks are enumerated among
# real streams and not alone in the file (the shape a player actually sees).
$FF -y -f lavfi -i "testsrc=s=320x240:r=25:d=8" -c:v mpeg4 "$WORK/v0.mp4" >/dev/null
$FF -y -f lavfi -i "sine=frequency=440:duration=8" -c:a aac "$WORK/a0.m4a" >/dev/null

# --- track 1 (fra): the GOLDEN-CUE strings, cue TWO carries bold overrides -------------
# Same strings as the other goldens' fra track, so the cross-file story holds: the same cues
# in srt/ass/vtt at the same times.  The override codes are what the parser must strip.
cat > "$WORK/sub1.ass" <<'EOF'
[Script Info]
Title: CYPlayer golden sub track 1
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

# --- track 2 (spa): distinct strings, cue THREE carries a position override + \N --------
# Distinct text on purpose: if both tracks answered the same strings, a test that switched
# tracks and saw the right strings would not know WHICH track they came from.
cat > "$WORK/sub2.ass" <<'EOF'
[Script Info]
Title: CYPlayer golden sub track 2
ScriptType: v4.00+
PlayResX: 384
PlayResY: 288

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Golden,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,2,10,10,10,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:00.50,0:00:02.00,Golden,,0,0,0,,PISTA-CUE-UNO
Dialogue: 0,0:00:02.50,0:00:04.00,Golden,,0,0,0,,PISTA-CUE-DOS
Dialogue: 0,0:00:04.50,0:00:06.00,Golden,,0,0,0,,{\pos(192,240)}PISTA-CUE-TRES-LINE-A\NPISTA-CUE-TRES-LINE-B
Dialogue: 0,0:00:06.50,0:00:08.00,Golden,,0,0,0,,PISTA-CUE-CUATRO
EOF

# --- mux: video + audio + two ass tracks, languages on the subtitle tracks -------------
# -c:s copy keeps the authored ASS payloads byte-for-byte inside the container — the
# decoder's job is the parsing, and re-encoding here would put the muxer's ass encoder
# (assenc.o) between the authored text and the decoder under test.
$FF -y \
  -i "$WORK/v0.mp4" -i "$WORK/a0.m4a" -i "$WORK/sub1.ass" -i "$WORK/sub2.ass" \
  -map 0:v -map 1:a -map 2 -map 3 \
  -c:v copy -c:a copy -c:s copy \
  -metadata:s:v:0 language=eng -metadata:s:a:0 language=eng \
  -metadata:s:s:0 language=fra -metadata:s:s:1 language=spa \
  "$OUT/golden-sub.mkv" >/dev/null

# --- what the REFERENCE decoder says on this fixture ------------------------------------
# Not the baseline itself — the baseline is authored (see header) — but the measurement the
# authored values are written from.  -map 0:s:N -f srt runs the decoder and re-encodes; the
# text that comes out is the decoder's answer after parsing, which is the thing under test.
echo "=== reference decoder, track 0 (fra) ==="
$FF -y -i "$OUT/golden-sub.mkv" -map 0:s:0 -f srt - 2>/dev/null
echo "=== reference decoder, track 1 (spa) ==="
$FF -y -i "$OUT/golden-sub.mkv" -map 0:s:1 -f srt - 2>/dev/null

# --- sync into the test module's rawfile (same one-directional rule as golden-snapshot.sh) --
RAW="${RAW:-$OUT/../../cyplayer/src/ohosTest/resources/rawfile}"
if [ -d "$(dirname "$RAW")" ] || [ -d "$RAW" ]; then
  mkdir -p "$RAW"
  cp "$OUT/golden-sub.mkv" "$OUT/expected_subs.json" "$RAW/"
  echo "synced fixture + baseline to $RAW"
else
  echo "no rawfile parent dir — skipped the sync (the scaffold is not in place yet)"
fi

echo "=== written ==="
ls -la "$OUT/golden-sub.mkv"
