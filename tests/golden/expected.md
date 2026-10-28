# Golden baseline — task 2.1 stream-info snapshot

Produced by the **native** FFmpeg 7.1.5 build (WSL, gcc 13, `--enable-gpl`
`--disable-x86asm`), not by the OHOS cross build — an independent reference, so the
smoke test can catch wrongness and not only regressions.

Regenerate with `third_party/build/golden.sh` then this script.

The golden is this snapshot, **not file hashes**: mp4 and mkv embed a creation
timestamp, so the bytes are not reproducible.  What is fixed is the authored content —
the track layout, the language tags, the two sine frequencies, the two ladder rungs,
and the three subtitle cues.

## golden.mp4

```
{
  "programs": [],
  "stream_groups": [],
  "streams": [
    {
      "index": 0,
      "codec_name": "mpeg4",
      "profile": "Simple Profile",
      "codec_type": "video",
      "width": 320,
      "height": 240,
      "pix_fmt": "yuv420p",
      "duration": "8.000000",
      "nb_frames": "200",
      "tags": {
        "language": "eng"
      }
    },
    {
      "index": 1,
      "codec_name": "mpeg4",
      "profile": "Simple Profile",
      "codec_type": "video",
      "width": 320,
      "height": 240,
      "pix_fmt": "yuv420p",
      "duration": "8.000000",
      "nb_frames": "200",
      "tags": {
        "language": "fra"
      }
    },
    {
      "index": 2,
      "codec_name": "aac",
      "profile": "LC",
      "codec_type": "audio",
      "sample_rate": "44100",
      "channels": 1,
      "channel_layout": "mono",
      "duration": "8.000000",
      "nb_frames": "346",
      "tags": {
        "language": "eng"
      }
    },
    {
      "index": 3,
      "codec_name": "aac",
      "profile": "LC",
      "codec_type": "audio",
      "sample_rate": "44100",
      "channels": 1,
      "channel_layout": "mono",
      "duration": "8.000000",
      "nb_frames": "346",
      "tags": {
        "language": "spa"
      }
    },
    {
      "index": 4,
      "codec_name": "mov_text",
      "codec_type": "subtitle",
      "duration": "8.000000",
      "nb_frames": "9",
      "tags": {
        "language": "fra"
      }
    }
  ],
  "format": {
    "filename": "/mnt/e/GitHub/CYPlayer-HOS/tests/golden/golden.mp4",
    "nb_streams": 5,
    "format_name": "mov,mp4,m4a,3gp,3g2,mj2",
    "duration": "8.000000",
    "size": "873005",
    "tags": {
      "major_brand": "isom",
      "minor_version": "512",
      "compatible_brands": "isomiso2mp41",
      "encoder": "Lavf61.7.103"
    }
  }
}
```

## golden.mkv

```
{
  "programs": [],
  "stream_groups": [],
  "streams": [
    {
      "index": 0,
      "codec_name": "mpeg4",
      "profile": "Simple Profile",
      "codec_type": "video",
      "width": 320,
      "height": 240,
      "pix_fmt": "yuv420p",
      "tags": {
        "language": "eng"
      }
    },
    {
      "index": 1,
      "codec_name": "mpeg4",
      "profile": "Simple Profile",
      "codec_type": "video",
      "width": 320,
      "height": 240,
      "pix_fmt": "yuv420p",
      "tags": {
        "language": "fra"
      }
    },
    {
      "index": 2,
      "codec_name": "aac",
      "profile": "LC",
      "codec_type": "audio",
      "sample_rate": "44100",
      "channels": 1,
      "channel_layout": "mono",
      "tags": {
        "language": "eng"
      }
    },
    {
      "index": 3,
      "codec_name": "aac",
      "profile": "LC",
      "codec_type": "audio",
      "sample_rate": "44100",
      "channels": 1,
      "channel_layout": "mono",
      "tags": {
        "language": "spa"
      }
    },
    {
      "index": 4,
      "codec_name": "ass",
      "codec_type": "subtitle",
      "duration": "8.023000",
      "tags": {
        "language": "fra"
      }
    }
  ],
  "format": {
    "filename": "/mnt/e/GitHub/CYPlayer-HOS/tests/golden/golden.mkv",
    "nb_streams": 5,
    "format_name": "matroska,webm",
    "duration": "8.023000",
    "size": "871945",
    "tags": {
      "COMPATIBLE_BRANDS": "isomiso2mp41",
      "MAJOR_BRAND": "isom",
      "MINOR_VERSION": "512",
      "ENCODER": "Lavf61.7.103"
    }
  }
}
```

## golden-hls/ — the master playlist, verbatim

HLS shape: two video variants (that is the multi-bitrate ladder), audio carried
per-variant, and one subtitle rendition.  Three muxer facts forced this shape and none
of them are guessable — they are recorded in golden.sh, and they are:
the group keys are the full words `agroup:` / `sgroup:` / `language:`; no output
stream may be referenced by two variant definitions; and a subtitle cannot be a
variant of its own, so it rides inside one and inherits that variant language.

So the HLS subtitle is authored as eng, not the fra the other two files carry.  That is
the muxer limit, not sloppiness — and read the next section before taking `eng`
literally: it is what the playlist says, not what the stream says.

```
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="sub",NAME="subtitle_0",DEFAULT=YES,LANGUAGE="eng",URI="low_vtt.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=488446,AVERAGE-BANDWIDTH=467939,RESOLUTION=160x120,AUDIO="group_aud",SUBTITLES="sub"
low.m3u8

#EXT-X-STREAM-INF:BANDWIDTH=715409,AVERAGE-BANDWIDTH=699649,RESOLUTION=320x240,AUDIO="group_aud",SUBTITLES="sub"
high.m3u8

```

Two things the probe cannot see here.  Both were measured 2026-10-21, and both are
FFmpeg's own behaviour rather than ours — which is exactly why they are written down
instead of being smoothed over:

- **No stream in the HLS golden carries a language.**  golden.sh asks for eng/fra/spa
  on every track, and the mp4 and the mkv both come out with them; the HLS path drops
  them on the way into the fMP4 tracks — ffprobe on `init_0.mp4` answers `und` for
  both of its streams.  The language survives only in the master playlist's own
  EXT-X-MEDIA line.  So a player that wants HLS track selection has to read the
  language off the playlist, not off the stream — which is a design fact, not a
  test-fixture quirk.
- **The subtitle rendition is not enumerated as a stream at all.**  Probing the master
  answers four streams: the two variants' video and audio.  The HLS demuxer builds its
  stream list from variant streams only, and an EXT-X-MEDIA `TYPE=SUBTITLES` rendition
  is playlist structure, not a stream.  Probed on its own, `low_vtt.m3u8` does answer
  webvtt — so the data is there, it is the master-level view that does not carry it.

So the HLS row of the baseline is four streams, every one of them `und`.  The mp4 and
the mkv are what carry the language-tagging requirement; HLS cannot.

## The subtitle cues — the checkable part

The same three cues in all three files (srt into mp4 as mov_text, ass into mkv, vtt
into HLS), at the same timestamps.  If the reader reports these strings at these
times, the subtitle path works end to end.

| start | end | text |
|---|---|---|
| 00:00:00.500 | 00:00:02.000 | GOLDEN-CUE-ONE |
| 00:00:02.500 | 00:00:04.000 | GOLDEN-CUE-TWO |
| 00:00:04.500 | 00:00:06.000 | GOLDEN-CUE-THREE |
| 00:00:06.500 | 00:00:08.000 | GOLDEN-CUE-FOUR |

## golden-sub.mkv — task 2.9's multi-track fixture

The three originals each carry exactly one subtitle track, and 2.9's verification asks for a
**multi-subtitle-track** source — so this fixture is new, not an edit to golden.mkv (2.1's
baseline is a snapshot of that file; growing it would rewrite a finished task's ground truth
for a new task's convenience).  Generator: `third_party/build/golden-sub.sh`.

Two ASS tracks (fra = the GOLDEN-CUE strings, spa = distinct PISTA-CUE strings — a track
switch has to be observable), same four cue windows, cue TWO carries `{\b1}…{\b0}` on the fra
track and cue THREE carries `{\pos(192,240)}` plus a `\N` line break on the spa track.  The
machine baseline is `expected_subs.json`.

What the reference decoder MEASURES on this fixture (native build, WSL — the same
different-binary rule as the snapshot above), recorded rather than smoothed:

- **Every timestamp carries a +23 ms offset** from the authored ASS times (authored 500 →
  reported 523).  Consistent across both tracks and all four cues.  The baseline records the
  measured numbers; the authored times are written here so the delta stays visible.
- **Style commands are stripped**: the reference's srt re-encode renders `{\b1}` as `<b>`
  markup derived from the parsed style flag — a passthrough of the raw text would have printed
  `{\b1}` itself — and `\N` as a real line break.  The parsed text is what the module reports.
- **An input-level seek decodes from the seek point onward**: after `-ss 3`, the event that
  COVERS 3.0 s (CUE-TWO, 2523–4023) is gone — its packet sits before the seek — and the list
  starts at CUE-THREE.  The reference reports times relative to the seek (1523 = 4523 − 3000);
  the module reports absolute media time, and the baseline records absolute.  What the spec's
  seek scenario asserts is **no stale**: nothing that ended before the target, list starting at
  the first event that starts at or after it.
