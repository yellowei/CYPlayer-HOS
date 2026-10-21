#!/bin/sh
# Writes tests/golden/expected.md — the stream-info snapshot that task 2.1's smoke test
# compares against.
#
# Produced by the NATIVE FFmpeg 7.1.5 build (WSL, gcc 13), not by the OHOS cross build.
# That is the whole point: an independent reference, so the smoke test can catch wrongness
# and not only regressions.  If the baseline came from our own device build the test would
# be grading its own homework.
#
# Run after golden.sh.  Both run in WSL.

FP="${FP:-$HOME/cybuild/native/bin/ffprobe}"
G="${G:-/mnt/e/GitHub/CYPlayer-HOS/tests/golden}"
E="$G/expected.md"

[ -x "$FP" ] || { echo "no native ffprobe at $FP (build it first)"; exit 1; }
command -v jq >/dev/null || { echo "jq needed (it strips the disposition noise)"; exit 1; }

ENT="stream=index,codec_type,codec_name,profile,width,height,pix_fmt,sample_rate,channels,channel_layout,duration,nb_frames:stream_tags=language:format=filename,nb_streams,format_name,duration,size"
# JSON, not the default writer: the default one drags 18 DISPOSITION lines in per stream
# and they bury the six fields that are the actual baseline.  JSON is also what the device
# test will diff against, so the baseline is already in the shape the comparison wants.
OUTF=json
FENCE='```'

{
echo "# Golden baseline — task 2.1 stream-info snapshot"
echo
echo "Produced by the **native** FFmpeg 7.1.5 build (WSL, gcc 13, \`--enable-gpl\`"
echo "\`--disable-x86asm\`), not by the OHOS cross build — an independent reference, so the"
echo "smoke test can catch wrongness and not only regressions."
echo
echo "Regenerate with \`third_party/build/golden.sh\` then this script."
echo
echo "The golden is this snapshot, **not file hashes**: mp4 and mkv embed a creation"
echo "timestamp, so the bytes are not reproducible.  What is fixed is the authored content —"
echo "the track layout, the language tags, the two sine frequencies, the two ladder rungs,"
echo "and the three subtitle cues."
echo

for f in golden.mp4 golden.mkv; do
  echo "## $f"
  echo
  echo "$FENCE"
  # jq drops the disposition block: ffprobe emits 18 lines of it per stream whatever
  # -show_entries asks for, and it buried the six fields that are the actual baseline.
  # language tags stay — distinguishing the tracks by language is what 2.1 enumerates.
  "$FP" -v quiet -show_format -show_streams -show_entries "$ENT" \
        -of "$OUTF" "$G/$f" | jq "del(.streams[].disposition)"
  echo "$FENCE"
  echo
done

echo "## golden-hls/ — the master playlist, verbatim"
echo
echo "HLS shape: two video variants (that is the multi-bitrate ladder), audio carried"
echo "per-variant, and one subtitle rendition.  Three muxer facts forced this shape and none"
echo "of them are guessable — they are recorded in golden.sh, and they are:"
echo "the group keys are the full words \`agroup:\` / \`sgroup:\` / \`language:\`; no output"
echo "stream may be referenced by two variant definitions; and a subtitle cannot be a"
echo "variant of its own, so it rides inside one and inherits that variant language."
echo
echo "So the HLS subtitle is eng, not the fra the other two files carry.  That is the"
echo "muxer limit, not sloppiness."
echo
echo "$FENCE"
cat "$G/golden-hls/golden.m3u8"
echo "$FENCE"
echo

echo "## The subtitle cues — the checkable part"
echo
echo "The same three cues in all three files (srt into mp4 as mov_text, ass into mkv, vtt"
echo "into HLS), at the same timestamps.  If the reader reports these strings at these"
echo "times, the subtitle path works end to end."
echo
echo "| start | end | text |"
echo "|---|---|---|"
echo "| 00:00:00.500 | 00:00:02.000 | GOLDEN-CUE-ONE |"
echo "| 00:00:02.500 | 00:00:04.000 | GOLDEN-CUE-TWO |"
echo "| 00:00:04.500 | 00:00:06.000 | GOLDEN-CUE-THREE |"
} > "$E"

echo "wrote $E"
