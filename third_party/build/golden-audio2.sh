#!/bin/sh
# Golden fixture for task 3.3 — a MULTI-AUDIO-TRACK source, which none of the goldens are
# (each carries exactly one audio track).  The task's 音轨切换 line needs two tracks to switch
# between, so the fixture is new, not an edit to golden.mkv (2.1's committed baseline is a
# snapshot of THAT file; growing it by a stream would rewrite a finished task's ground truth
# for a new task's convenience — the same reasoning golden-sub.sh states).
#
# Runs in WSL against the NATIVE build (same rule as golden.sh / golden-sub.sh — the reference
# tool is a different binary from the thing under test, so the baseline can catch wrongness
# and not only regressions).
#
# MKV, because it carries multiple audio tracks natively.  Both tracks are AAC at 48 kHz
# stereo — SAME format on purpose: the renderer's format is fixed at audio_open (the first
# track's rate/channels — ohaudio's ladder cannot re-shape a live renderer, audio.h states it),
# so a switch is only honest between tracks that share the format.  A real multi-language
# source is exactly that shape.
#
# 440 Hz vs 660 Hz — DIFFERENT content per track, so the per-frame checksums differ and a
# track switch is observable (two tracks with identical audio would test the plumbing and
# nothing else — golden-sub.sh's reasoning, applied to sound).
#
# The baseline is AUTHORED (tests/golden/expected_audio2.json + the section in expected.md),
# written from what the reference tools MEASURE on this fixture (the framemd5 + ffprobe prints
# below), not from what the decoder is assumed to do.  Regenerate the fixture, then re-measure,
# then reconcile by hand.

set -e

FF="${FF:-$HOME/cybuild/bin/ffmpeg}"
FP="${FP:-$HOME/cybuild/bin/ffprobe}"
OUT="${OUT:-/mnt/e/GitHub/CYPlayer-HOS/tests/golden}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

[ -x "$FF" ] || { echo "no native ffmpeg at $FF (build it first)"; exit 1; }
[ -x "$FP" ] || { echo "no native ffprobe at $FP (build it first)"; exit 1; }
mkdir -p "$OUT"

# --- one video + two audio tracks, so the file is the shape a player actually sees ---------
$FF -y -f lavfi -i "testsrc=s=320x240:r=25:d=8" -c:v mpeg4 "$WORK/v0.mp4" >/dev/null
$FF -y -f lavfi -i "sine=frequency=440:duration=8" -c:a aac -ar 48000 -ac 2 "$WORK/a0.m4a" >/dev/null
$FF -y -f lavfi -i "sine=frequency=660:duration=8" -c:a aac -ar 48000 -ac 2 "$WORK/a1.m4a" >/dev/null

# --- mux: video + two aac tracks, languages on the audio tracks -----------------------------
# -c:a copy keeps the authored AAC payloads byte-for-byte inside the container — the decoder's
# job is the decoding, and re-encoding here would put the encoder between the authored tone
# and the decoder under test (golden-sub.sh's -c:s copy reasoning, applied to audio).
$FF -y \
  -i "$WORK/v0.mp4" -i "$WORK/a0.m4a" -i "$WORK/a1.m4a" \
  -map 0:v -map 1 -map 2 \
  -c:v copy -c:a copy \
  -metadata:s:v:0 language=eng -metadata:s:a:0 language=eng -metadata:s:a:1 language=spa \
  "$OUT/golden-audio2.mkv" >/dev/null

# --- what the REFERENCE tools say on this fixture -------------------------------------------
# Not the baseline itself — the baseline is authored (see header) — but the measurement the
# authored values are written from.  framemd5 prints one line per output frame, in order
# (golden-frames.sh's tool); ffprobe answers the stream list and frame counts.
for idx in 1 2; do
  echo "=== reference stream $idx (ffprobe) ==="
  "$FP" -v quiet -show_streams -select_streams "$idx" -of json "$OUT/golden-audio2.mkv"
  echo "=== reference framemd5, audio track $idx ==="
  "$FF" -v quiet -i "$OUT/golden-audio2.mkv" -map "0:$idx" -f framemd5 - 2>/dev/null
done

# --- sync into the test module's rawfile (same one-directional rule as golden-sub.sh) --------
RAW="${RAW:-$OUT/../../cyplayer/src/ohosTest/resources/rawfile}"
if [ -d "$(dirname "$RAW")" ] || [ -d "$RAW" ]; then
  mkdir -p "$RAW"
  cp "$OUT/golden-audio2.mkv" "$RAW/" 2>/dev/null || true
  [ -f "$OUT/expected_audio2.json" ] && cp "$OUT/expected_audio2.json" "$RAW/"
  echo "synced fixture (+ baseline when authored) to $RAW"
else
  echo "no rawfile parent dir — skipped the sync (the scaffold is not in place yet)"
fi
