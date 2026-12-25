#!/bin/sh
# Writes tests/golden/expected_frames.json — the decoded-frame baseline for task 2.2.
#
# Same principle as golden-snapshot.sh, same reason: produced by the NATIVE FFmpeg 7.1.5
# (WSL, gcc 13), not by the OHOS cross build.  A baseline from the thing under test could
# only catch regressions.
#
# WHAT IS ASSERTED, and what is not:
#   - the per-frame METADATA sequence (pts, duration, key flag, format, dimensions /
#     sample rate) — deterministic across asm postures, so it holds on arm64 too;
#   - a CHECKSUM, audio only.  AAC's fixed-point decoder is deterministic per spec, so its
#     samples survive an asm change.  Video does not get a checksum on purpose: FFmpeg's
#     IDCT/asm implementations are not bit-exact with each other, so a video checksum would
#     be a baseline that happens to pass today (the reference build and the x86_64 emulator
#     build both have asm off) and breaks the moment the test runs on the arm64 target where
#     NEON is on.  Pixel correctness is 2.4's job.
#
# The audio checksum comes from `framemd5`, FFmpeg's own per-frame hash tool, so it is
# independent of our code; the device side computes the same MD5 over the decoded frame
# converted to s16.  That those two agree is not assumed — third_party/build/check-md5.sh
# measures it, and measured 2026-10-22 they do, frame for frame.
#
# A CROSS-CHECK THE BASELINE ITSELF SHOWS, measured the same day.  golden.mp4 and golden.mkv
# carry the SAME aac streams (golden.sh encodes them once and `-c:a copy`s both), so their
# decoded samples have to agree — and they do, offset by one frame: the mkv's frame 1 hash is
# the mp4's frame 0 hash, byte for byte.  The mkv's frame 0 is the AAC PRIMING frame (pts 0,
# no duration), which the mp4's edit list drops and the mkv keeps.  The HLS audio, re-encoded
# from the same sine by the same encoder, matches the mkv frame for frame.  Three containers,
# one set of samples — that is the determinism this baseline is built on, visible in the data
# rather than asserted in prose.
#
# ORDER: frames are listed in DECODE order, because that is what a decoder emits and what
# both sides produce.  For a stream with B-frames that is not presentation order; the golden
# sources have no B-frames, so here they coincide — and the baseline says decode order
# anyway so nobody has to remember that.
#
# 100 frames per stream, which is what task 2.2 asks for and is a real cap now that the
# goldens are 8 seconds (200 video frames, ~345 audio frames per stream).
#
# Subtitle streams are excluded: subtitle decoding is task 2.9.

set -e

FF="${FF:-$HOME/cybuild/bin/ffmpeg}"
FP="${FP:-$HOME/cybuild/bin/ffprobe}"
G="${G:-/mnt/e/GitHub/CYPlayer-HOS/tests/golden}"
CAP=100

[ -x "$FP" ] || { echo "no native ffprobe at $FP (build it first)"; exit 1; }
[ -x "$FF" ] || { echo "no native ffmpeg at $FF (build it first)"; exit 1; }
command -v jq >/dev/null || { echo "jq needed"; exit 1; }

# A field the reference tool did NOT report is dropped from the baseline, and a field the
# baseline does not have is NOT asserted.  That is deliberate, and it is the second half of
# "no mapping layer": the first half is that the names are the C struct's, the second is that
# the baseline never claims a value the reference tool did not actually produce.  Defaults
# here would be fabrications — measured 2026-10-22: ffprobe's AUDIO frame record has no
# sample_rate at all (it is a stream-level field), and the AAC priming frame has no duration.
# A `// 0` on those reads as an assertion, and the device side — whose AVFrame does carry a
# real sample_rate — would fail every audio frame on a number the reference never said.
#
# AUDIO sample_fmt is overridden to "s32p" below: ffprobe -show_frames decodes with the FLOAT
# `aac` decoder (fltp), but the device's decodeStream forces the FIXED-POINT `aac_fixed`
# decoder (decode.c) for cross-asm determinism, and aac_fixed outputs s32p.  The checksum is
# already aac_fixed's (framemd5 -c:a aac_fixed above); recording s32p keeps the format
# assertion aligned with the decoder the device actually uses.  All golden audio is AAC.
JQFRAMES='
def us: if . == null then null elif type == "string" then (tonumber * 1000000 | round) else . end;
{
  file: $file,
  stream_index: $idx,
  media_type: $ty,
  frames: [ $fr[0].frames[:100] | to_entries[] | {
    n:              .key,
    pts_us:         (.value.pts_time      | us),
    duration_us:    (.value.duration_time | us),
    key:            .value.key_frame,
    pix_fmt:        .value.pix_fmt,
    pict_type:      .value.pict_type,
    width:          .value.width,
    height:         .value.height,
    sample_fmt:     (if $ty == "audio" then "s32p" else .value.sample_fmt end),
    sample_rate:    .value.sample_rate,
    channels:       .value.channels,
    channel_layout: .value.channel_layout,
    nb_samples:     .value.nb_samples,
    checksum:       (if $ty == "audio" then $hs[0][.key] else null end)
  } | del(.. | select(. == null)) ]
}
'

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

OUT="$G/expected_frames.json"
: > "$W/parts"

for f in golden.mp4 golden.mkv golden-hls/golden.m3u8 golden-h264.mp4 golden-h265.mp4; do
  # Which streams to walk: video and audio only.
  #
  # Read the top-level `streams` array out of JSON, NOT csv=p=0.  Measured 2026-10-22:
  # csv output on the HLS master emits TWELVE lines, not four — the HLS demuxer gives each
  # variant its own program, and `-show_entries stream=` matches the streams nested under
  # each program as well as the top-level ones, with a blank line between sections.  So the
  # naive loop walks every HLS stream twice.  mp4 and mkv have no programs, which is why the
  # bug only shows on HLS.  `.streams[]` in JSON is the top-level list and nothing else,
  # and it is the same list the 2.1 baseline and D15 count from.
  for spec in $("$FP" -v quiet -show_entries stream=index,codec_type -of json "$G/$f" \
                | jq -r '.streams[] | "\(.index),\(.codec_type)"' \
                | grep -E ',(video|audio)$'); do
    idx="${spec%,*}"
    ty="${spec#*,}"

    "$FP" -v quiet -show_frames -select_streams "$idx" -of json "$G/$f" > "$W/frames.json"

    if [ "$ty" = audio ]; then
      # framemd5 prints one line per output frame, in order: "#stream#, dts, pts, duration,
      # size, hash".  Header lines are '#'-prefixed.  The hash is the last column.
      # -c:a aac_fixed: the spec's FIXED-POINT AAC decoder, deterministic across asm postures.
      # The default float `aac` decoder is not bit-exact between NEON (arm64 device) and x86
      # (this reference build) — measured 2026-12-25: golden.mp4 audio frame 7 differed.  The
      # device's decodeStream forces aac_fixed for the same reason (decode.c), so the two agree.
      "$FF" -v quiet -c:a aac_fixed -i "$G/$f" -map "0:$idx" -f framemd5 - 2>/dev/null \
        | grep -v '^#' | awk '{print $NF}' | jq -R . | jq -s . > "$W/hashes.json"
    else
      echo '[]' > "$W/hashes.json"
    fi

    # --slurpfile, not --argjson "$(cat …)": the latter puts the whole document on the
    # command line, and an 8-second file's frame dump is past the argument-size limit
    # (measured — it dies with "Argument list too long" on the first mp4).  --slurpfile
    # wraps each file's value in a one-element array, hence $fr[0] / $hs[0] above.
    jq -n --arg file "$f" --arg ty "$ty" --argjson idx "$idx" \
          --slurpfile fr "$W/frames.json" --slurpfile hs "$W/hashes.json" \
          "$JQFRAMES" >> "$W/parts"
  done
done

jq -s '{ version: 1, cap: 100, order: "decode", files: . }' "$W/parts" > "$OUT"
echo "wrote $OUT ($(jq '.files | length' "$OUT") streams)"

# --- sync into the test module's rawfile -----------------------------------------------
# Same one-directional copy as golden-snapshot.sh: tests/golden/ is the source of truth,
# rawfile/ is the only place the on-device test can read from.
RAW="${RAW:-$G/../../cyplayer/src/ohosTest/resources/rawfile}"
if [ -d "$(dirname "$RAW")" ]; then
  mkdir -p "$RAW"
  cp "$OUT" "$RAW/"
  echo "synced $OUT to $RAW"
fi
