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

FP="${FP:-$HOME/cybuild/bin/ffprobe}"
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
echo "So the HLS subtitle is authored as eng, not the fra the other two files carry.  That is"
echo "the muxer limit, not sloppiness — and read the next section before taking \`eng\`"
echo "literally: it is what the playlist says, not what the stream says."
echo
echo "$FENCE"
cat "$G/golden-hls/golden.m3u8"
echo "$FENCE"
echo
echo "Two things the probe cannot see here.  Both were measured 2026-10-21, and both are"
echo "FFmpeg's own behaviour rather than ours — which is exactly why they are written down"
echo "instead of being smoothed over:"
echo
echo "- **No stream in the HLS golden carries a language.**  golden.sh asks for eng/fra/spa"
echo "  on every track, and the mp4 and the mkv both come out with them; the HLS path drops"
echo "  them on the way into the fMP4 tracks — ffprobe on \`init_0.mp4\` answers \`und\` for"
echo "  both of its streams.  The language survives only in the master playlist's own"
echo "  EXT-X-MEDIA line.  So a player that wants HLS track selection has to read the"
echo "  language off the playlist, not off the stream — which is a design fact, not a"
echo "  test-fixture quirk."
echo "- **The subtitle rendition is not enumerated as a stream at all.**  Probing the master"
echo "  answers four streams: the two variants' video and audio.  The HLS demuxer builds its"
echo "  stream list from variant streams only, and an EXT-X-MEDIA \`TYPE=SUBTITLES\` rendition"
echo "  is playlist structure, not a stream.  Probed on its own, \`low_vtt.m3u8\` does answer"
echo "  webvtt — so the data is there, it is the master-level view that does not carry it."
echo
echo "So the HLS row of the baseline is four streams, every one of them \`und\`.  The mp4 and"
echo "the mkv are what carry the language-tagging requirement; HLS cannot."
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
echo "| 00:00:06.500 | 00:00:08.000 | GOLDEN-CUE-FOUR |"
} > "$E"

# --- expected.json — the machine-readable baseline the device test asserts against -----
#
# Field names here are the ones demux.h publishes, NOT ffprobe's own, and that is the
# point: the ArkTS test compares field-for-field with no mapping layer in between.  A
# mapping layer is where a test starts agreeing with itself instead of with the reference
# tool, and a baseline that agrees with itself catches nothing.
#
# Types are normalised on purpose.  ffprobe's JSON emits sample_rate, duration and
# nb_frames as STRINGS and channels/index as numbers; the NAPI side returns numbers for
# every one of them.  Without this, a third of the diffs would be type mismatches.
#
# "Not reported" stays its own value: -1 for durations, 0 for counts, "" for strings —
# matching demux.h's DEMUX_NO_DURATION.  matroska leaves per-stream duration unset on the
# video and audio streams (see the mkv section above: only the subtitle carries one), and
# that is baseline content, not a gap.
JQBASE='
def num: if . == null then 0 elif . == "N/A" then 0 elif type == "string" then tonumber else . end;
def us:  if . == null then -1 elif . == "N/A" then -1 elif type == "string" then (tonumber * 1000000 | round) else (. * 1000000 | round) end;
def lang: (.tags.language // "");
{
  file: $file,
  stages: $stages,
  container: .format.format_name,
  duration_us: (.format.duration | us),
  nb_streams: (.streams | length),
  streams: [ .streams[] | {
    index:          (.index | num),
    codec_type:     (.codec_type // ""),
    codec_name:     (.codec_name // ""),
    profile:        (.profile // ""),
    width:          (.width | num),
    height:         (.height | num),
    pix_fmt:        (.pix_fmt // ""),
    sample_rate:    (.sample_rate | num),
    channels:       (.channels | num),
    channel_layout: (.channel_layout // ""),
    duration_us:    (.duration | us),
    nb_frames:      (.nb_frames | num),
    language:       lang
  } ]
}
'

J="$G/expected.json"
{
  for f in golden.mp4 golden.mkv golden-hls/golden.m3u8; do
    # `stages` is the set of files that have to be physically present on the device for
    # this probe to answer at all — and it is in the baseline rather than in the test
    # because the test cannot infer it.  The mp4 and the mkv need only themselves.  The
    # HLS master needs its entire tree: the demuxer opens the master, then opens the
    # variant playlists it names, then the init segment and the media segments each variant
    # names.  Give it the master alone and it opens fine, finds nothing to follow, and
    # reports ZERO streams — which is the trap this field exists to close (measured
    # 2026-10-21: the first run of the device test failed on exactly that).
    d="$(dirname "$f")"
    if [ "$d" = "golden-hls" ]; then
      STAGES="$(cd "$G/golden-hls" && ls -1 | sed 's|^|golden-hls/|' | jq -R . | jq -s 'map(ltrimstr("golden-hls/"))')"
    else
      STAGES="$(jq -nc --arg x "$f" '[$x]')"
    fi
    "$FP" -v quiet -show_format -show_streams -show_entries "$ENT" -of json "$G/$f" \
      | jq -c --arg file "$f" --argjson stages "$STAGES" "$JQBASE"
  done
} | jq -s '{ version: 1, files: . }' > "$J"
echo "wrote $J"

# --- sync the goldens into the test module's rawfile -----------------------------------
# tests/golden/ is the source of truth; rawfile/ is what actually ships inside the test
# HAP, because that is the only place the on-device test can read a file from.  The copy
# is one-directional and this script owns it — edit the goldens, rerun, both land.
#
# The HLS tree is flattened on purpose: the master references its variants by bare
# filename and the variants reference their segments the same way, so every file has to
# sit in one directory together.  Nothing collides with golden.mp4 / golden.mkv.
RAW="${RAW:-$G/../../cyplayer/src/ohosTest/resources/rawfile}"
if [ -d "$(dirname "$RAW")" ] || [ -d "$RAW" ]; then
  mkdir -p "$RAW"
  cp "$G/golden.mp4" "$G/golden.mkv" "$G/golden-h264.mp4" "$G/golden-h265.mp4" "$J" "$RAW/"
  cp "$G"/golden-hls/* "$RAW/"
  echo "synced $(ls "$RAW" | wc -l) files to $RAW"
else
  echo "no rawfile parent dir — skipped the sync (the scaffold is not in place yet)"
fi

echo "wrote $E"
