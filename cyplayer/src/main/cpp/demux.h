/*
 * The demux layer — task 2.1: open a source with avformat, probe it, enumerate the streams.
 * This is the bottom of the native kernel (D1); 2.2 puts a decode thread on top of it, so
 * the shape here is chosen for that and not for the smoke test that first exercises it.
 *
 * URLs route by prefix: smbp:// goes through the D3 bridge (avio_alloc_context over
 * libsmb2), everything else goes straight to avformat.  That routing is the entire reason
 * the bridge exists — FFmpeg has no SMB client that does not drag in libsmbclient, and
 * libsmbclient would force --enable-gpl and rewrite D12's licence posture on the spot.
 *
 * Field names here are read off the installed headers, not recalled: FFmpeg 7.x renamed
 * the codecpar channel layout field to ch_layout, and profile lives on codecpar, not on
 * the codec.  Getting these from memory is how you end up with a struct that silently
 * reports zeros.
 */
#ifndef CYPLAYER_DEMUX_H
#define CYPLAYER_DEMUX_H

#include <stddef.h>

/* Headroom, not a limit we expect to hit — the golden files carry five streams each.
 * Fixed-size because the smoke test wants no allocation on the path being tested. */
#define DEMUX_MAX_STREAMS 16
#define DEMUX_NAME        64

/* Seconds, as a decimal count of microseconds.  -1 means the container genuinely does not
 * report it — which is a real answer and not a failure: matroska leaves per-stream duration
 * unset where mp4 fills it in, and that difference is part of the golden baseline rather
 * than a surprise to be smoothed over. */
#define DEMUX_NO_DURATION (-1LL)

struct demux_stream {
  int index;                       /* the avformat stream index, not a display order */
  char codec_type[16];             /* video | audio | subtitle */
  char codec_name[DEMUX_NAME];
  char profile[DEMUX_NAME];        /* empty when the codec has no profile for this stream */
  int width, height;               /* video only, 0 otherwise */
  char pix_fmt[32];                /* video only */
  int sample_rate, channels;       /* audio only, 0 otherwise */
  char channel_layout[32];         /* audio only */
  long long duration_us;           /* DEMUX_NO_DURATION when not reported */
  long long nb_frames;             /* 0 when not known, which is FFmpeg's own answer too */
  char language[16];               /* the stream's language tag, empty when absent */
};

struct demux_info {
  char container[DEMUX_NAME];      /* avformat's own format name list, e.g. "mov,mp4,m4a,…" */
  long long duration_us;
  unsigned int nb_streams;
  struct demux_stream streams[DEMUX_MAX_STREAMS];
};

/* Opens `url`, runs avformat_find_stream_info, and fills `out`.  Returns 0 on success, or
 * -1 with a reason in `err` — the reason is the point, because "it did not open" without
 * one cannot be told apart from a wrong path.  Everything it allocates is freed before it
 * returns; nothing here outlives the call. */
int demux_probe(const char *url, struct demux_info *out, char *err, size_t errlen);

#endif /* CYPLAYER_DEMUX_H */
