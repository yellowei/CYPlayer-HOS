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
      "duration": "2.000000",
      "nb_frames": "50",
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
      "duration": "2.000000",
      "nb_frames": "50",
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
      "duration": "2.000000",
      "nb_frames": "88",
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
      "duration": "2.000000",
      "nb_frames": "88",
      "tags": {
        "language": "spa"
      }
    },
    {
      "index": 4,
      "codec_name": "mov_text",
      "codec_type": "subtitle",
      "duration": "6.000000",
      "nb_frames": "7",
      "tags": {
        "language": "fra"
      }
    }
  ],
  "format": {
    "filename": "/mnt/e/GitHub/CYPlayer-HOS/tests/golden/golden.mp4",
    "nb_streams": 5,
    "format_name": "mov,mp4,m4a,3gp,3g2,mj2",
    "duration": "2.000000",
    "size": "276215",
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
      "duration": "6.023000",
      "tags": {
        "language": "fra"
      }
    }
  ],
  "format": {
    "filename": "/mnt/e/GitHub/CYPlayer-HOS/tests/golden/golden.mkv",
    "nb_streams": 5,
    "format_name": "matroska,webm",
    "duration": "6.023000",
    "size": "275255",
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

So the HLS subtitle is eng, not the fra the other two files carry.  That is the
muxer limit, not sloppiness.

```
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="sub",NAME="subtitle_0",DEFAULT=YES,LANGUAGE="eng",URI="low_vtt.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=497633,AVERAGE-BANDWIDTH=453855,RESOLUTION=160x120,AUDIO="group_aud",SUBTITLES="sub"
low.m3u8

#EXT-X-STREAM-INF:BANDWIDTH=642508,AVERAGE-BANDWIDTH=638735,RESOLUTION=320x240,AUDIO="group_aud",SUBTITLES="sub"
high.m3u8

```

## The subtitle cues — the checkable part

The same three cues in all three files (srt into mp4 as mov_text, ass into mkv, vtt
into HLS), at the same timestamps.  If the reader reports these strings at these
times, the subtitle path works end to end.

| start | end | text |
|---|---|---|
| 00:00:00.500 | 00:00:02.000 | GOLDEN-CUE-ONE |
| 00:00:02.500 | 00:00:04.000 | GOLDEN-CUE-TWO |
| 00:00:04.500 | 00:00:06.000 | GOLDEN-CUE-THREE |
