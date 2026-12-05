/*
 * Task 2.1's demux layer — see demux.h for what it is for.
 *
 * One routing rule, and it is the whole point of D3: smbp:// goes through the bridge,
 * everything else goes straight to avformat.  Above this file a source is a source; the
 * difference stops here.  It lives in demux_open now, and only there — 2.2's decode layer
 * opens its sources through that function rather than getting a second copy of the rule to
 * drift out of sync with the first.
 *
 * Two ownership facts read off the source rather than recalled, because both are the kind
 * that silently double-free:
 *   - avformat_open_input's documented custom-IO path is "preallocate the format context
 *     and set its pb field", and a user-supplied context is freed on failure — so the
 *     failure paths here must not free it again.
 *   - avformat_close_input calls avio_close() on s->pb UNLESS AVFMT_FLAG_CUSTOM_IO is set
 *     (libavformat/demux.c:384).  We supplied the pb, so the flag is not optional; without
 *     it the bridge's AVIOContext gets closed by avformat and again by us.
 */
#include "demux.h"
#include "avio_smbp.h"

#include <stdio.h>
#include <string.h>
#include <stdlib.h>

#include <libavformat/avformat.h>
#include <libavformat/avio.h>

#include <libavcodec/codec_par.h>
#include <libavcodec/codec_desc.h> /* AVCodecDescriptor, avcodec_descriptor_get */
#include <libavcodec/codec_id.h>   /* avcodec_profile_name */
#include <libavcodec/defs.h>       /* AV_PROFILE_UNKNOWN — it lives here, not in codec_id.h */

#include <libavutil/avutil.h>      /* av_get_media_type_string, AV_NOPTS_VALUE, AV_TIME_BASE */
#include <libavutil/channel_layout.h>
#include <libavutil/dict.h>
#include <libavutil/error.h>
#include <libavutil/mathematics.h> /* av_rescale_q */
#include <libavutil/pixdesc.h>
#include <libavutil/rational.h>
#include <libavutil/time.h>        /* av_gettime_relative — the open deadline's clock */

#define SMBP_PREFIX "smbp://"

/* Task 6.3: a network open has to answer inside the platform's main-thread watchdog.
 * Measured 2026-12-05 (fixture/har-consumer): a host whose name resolves to a blackholed
 * address held prepare() 5.6 s, and the system killed the process with THREAD_BLOCK_6S.
 * The socket option bounds the connect; this deadline bounds open + find_stream_info
 * together — DNS resolution included, which the option never covered. */
#define CYP_NET_OPEN_TIMEOUT_US (2000 * 1000)

/* The deadline test, handed to libavformat as AVFormatContext.interrupt_callback.  It is
 * called from wherever libavformat blocks, so it must stay branch-free and allocation-free;
 * the opaque pointer is the demux_source itself (its lifetime outlives the open). */
static int open_interrupt(void *opaque) {
  struct demux_source *s = (struct demux_source *)opaque;

  /* Task 6.3b: the caller's own give-up, checked before the deadline so a cancel answers at
   * once rather than at the deadline. */
  if (s->cancel_flag && *s->cancel_flag) {
    s->open_cancelled = 1;
    return 1;
  }
  if (s->open_deadline_us > 0 && av_gettime_relative() >= s->open_deadline_us) {
    s->open_timed_out = 1;
    return 1;
  }
  return 0;
}

/* file paths and the smbp bridge have their own bounds; everything else that names a
 * protocol gets the deadline. */
static int is_network_url(const char *url) {
  return strstr(url, "://") != NULL;
}

/* Fixed buffers, no allocation on the path under test — the smoke test should be failing
 * for reasons to do with demuxing, not with our bookkeeping. */
struct smbp_parts {
  char server[256], share[256], path[256];
  char user[128], password[128];
};

static void put(char *dst, size_t n, const char *src) {
  if (!dst || n == 0)
    return;
  if (!src) {
    dst[0] = '\0';
    return;
  }
  snprintf(dst, n, "%s", src);
}

#define FAIL(reason) do { snprintf(err, errlen, "%s", (reason)); goto fail; } while (0)

/* Per-stream duration lives in the stream's own time base, so it needs rescaling; and for
 * some containers avformat does not report it at all (matroska among them — measured on the
 * golden files, ffprobe answers N/A there where mp4 answers 2.000000).  "Not reported" is
 * therefore a value of its own, not zero: a baseline that cannot tell those apart cannot
 * catch a regression that turns a reported duration into an unreported one. */
static long long duration_to_us(int64_t d, AVRational tb) {
  const AVRational us = { 1, 1000000 };

  if (d == AV_NOPTS_VALUE || d == 0)
    return DEMUX_NO_DURATION;
  if (tb.num <= 0 || tb.den <= 0)
    return DEMUX_NO_DURATION;
  return (long long)av_rescale_q(d, tb, us);
}

/* smbp://[user[:password]@]server[:port]/share/path
 *
 * `path` comes out share-relative with NO leading slash.  That is measured, not stylistic:
 * libsmb2's smb2_open fails when the path carries one (2026-10-21, the probe went through
 * the moment the slash came off), so the URL form and the bridge argument differ here and
 * the conversion belongs in this function. */
static int parse_smbp(const char *url, struct smbp_parts *pp, char *err, size_t errlen) {
  const char *p = url + strlen(SMBP_PREFIX);
  const char *at = strchr(p, '@');
  const char *slash, *seg2;
  size_t n;

  memset(pp, 0, sizeof *pp);

  if (at) {
    const char *c = strchr(p, ':');
    if (c && c < at) {                                   /* user:password@ */
      n = (size_t)(c - p);
      if (n >= sizeof pp->user) FAIL("smbp: user too long");
      memcpy(pp->user, p, n); pp->user[n] = '\0';
      n = (size_t)(at - c - 1);
      if (n >= sizeof pp->password) FAIL("smbp: password too long");
      memcpy(pp->password, c + 1, n); pp->password[n] = '\0';
    } else {
      n = (size_t)(at - p);
      if (n >= sizeof pp->user) FAIL("smbp: user too long");
      memcpy(pp->user, p, n); pp->user[n] = '\0';
    }
    p = at + 1;
  }

  slash = strchr(p, '/');
  if (!slash || !slash[1])
    FAIL("smbp url needs server and share: smbp://[user[:pass]@]server/share/path");

  n = (size_t)(slash - p);
  if (n >= sizeof pp->server) FAIL("smbp: server too long");
  memcpy(pp->server, p, n); pp->server[n] = '\0';
  /* A :port stays attached — smb_target.server is documented as host[:port], so splitting
   * it here would only add a place to be wrong. */

  seg2 = slash + 1;
  slash = strchr(seg2, '/');
  if (!slash || !slash[1])
    FAIL("smbp url needs a path inside the share");

  n = (size_t)(slash - seg2);
  if (n >= sizeof pp->share) FAIL("smbp: share too long");
  memcpy(pp->share, seg2, n); pp->share[n] = '\0';

  /* No leading slash — see the comment above. */
  put(pp->path, sizeof pp->path, slash + 1);

  return 0;

fail:
  return -1;
}

static void fill_stream(struct demux_stream *ds, const AVStream *st) {
  const AVCodecParameters *par = st->codecpar;
  const AVDictionaryEntry *lang;
  char buf[128];

  ds->index = (int)st->index;
  put(ds->codec_type, sizeof ds->codec_type, av_get_media_type_string(par->codec_type));

  /* The descriptor gives the codec name without opening a decoder, which is the whole
   * idea of a probe — opening a decoder per stream is 2.2's job. */
  if (par->codec_id != AV_CODEC_ID_NONE) {
    const AVCodecDescriptor *desc = avcodec_descriptor_get(par->codec_id);
    put(ds->codec_name, sizeof ds->codec_name, desc ? desc->name : NULL);
  }

  /* avcodec_profile_name takes the id directly, which is what we have; the codec-based
   * av_get_profile_name would need a opened AVCodec, which a probe does not have. */
  if (par->profile != AV_PROFILE_UNKNOWN)
    put(ds->profile, sizeof ds->profile, avcodec_profile_name(par->codec_id, par->profile));

  if (par->codec_type == AVMEDIA_TYPE_VIDEO) {
    ds->width = par->width;
    ds->height = par->height;
    if (par->format != AV_PIX_FMT_NONE)
      put(ds->pix_fmt, sizeof ds->pix_fmt, av_get_pix_fmt_name(par->format));
  }

  if (par->codec_type == AVMEDIA_TYPE_AUDIO) {
    ds->sample_rate = par->sample_rate;
    ds->channels = par->ch_layout.nb_channels;
    if (par->ch_layout.nb_channels > 0 &&
        av_channel_layout_describe(&par->ch_layout, buf, sizeof buf) > 0)
      put(ds->channel_layout, sizeof ds->channel_layout, buf);
  }

  ds->duration_us = duration_to_us(st->duration, st->time_base);
  ds->nb_frames = (long long)st->nb_frames;

  lang = av_dict_get(st->metadata, "language", NULL, 0);
  put(ds->language, sizeof ds->language, lang ? lang->value : NULL);
}

/* One cleanup path, used by every exit.  It has to be one path: avformat_open_input frees a
 * user-supplied context on failure and sets the caller's pointer to NULL, so a hand-written
 * per-branch cleanup either double-frees or leaks, and it is the double-free that shows up
 * three days later.  The bridge is ours on every path — avformat never owned it, which is
 * exactly what AVFMT_FLAG_CUSTOM_IO records.
 *
 * The order is load-bearing too: the format context can still reach through pb while it
 * closes, so the bridge has to outlive it.  Public now because the decode layer opens its
 * sources through demux_open, and whatever opens has to close. */
void demux_close(struct demux_source *src) {
  if (src->fmt)
    avformat_close_input(&src->fmt);   /* sets it to NULL itself */
  if (src->bridge) {
    avio_smbp_close(src->bridge);
    src->bridge = NULL;
  }
}

int demux_open(const char *url, struct demux_source *src, char *err, size_t errlen) {
  return demux_open_cancellable(url, src, NULL, err, errlen);
}

int demux_open_cancellable(const char *url, struct demux_source *src,
                           volatile int *cancel_flag, char *err, size_t errlen) {
  struct smbp_parts pp;
  struct smb_target t;
  AVDictionary *opts = NULL;
  int is_smbp, ret;

  memset(src, 0, sizeof *src);
  src->cancel_flag = cancel_flag;   /* task 6.3b — the memset above made it NULL */
  err[0] = '\0';

  if (!url || !url[0])
    FAIL("no url given");

  is_smbp = (strncmp(url, SMBP_PREFIX, strlen(SMBP_PREFIX)) == 0);

  /* Task 5.3 (spec SMB 共享协议): the OLD smb:// prefix (the source project's libsmbclient
   * spelling — the BREAKING change to smbp://) must answer a DISTINGUISHABLE error that
   * NAMES the replacement, not FFmpeg's generic "Protocol not found".  The check lands
   * before the open, so it costs no round-trip. */
  if (!is_smbp && strncmp(url, "smb://", 6) == 0)
    FAIL("protocol smb:// is not supported (the source project's libsmbclient spelling) — "
         "use smbp:// (the libsmb2 bridge) instead");

  src->fmt = avformat_alloc_context();
  if (!src->fmt)
    FAIL("out of memory");

  /* Task 6.3: arm the deadline before the first blocking call.  The callback's opaque is
   * this struct, whose lifetime already outlives the open (the caller closes it). */
  src->fmt->interrupt_callback.callback = open_interrupt;
  src->fmt->interrupt_callback.opaque = src;
  if (!is_smbp && is_network_url(url))
    src->open_deadline_us = av_gettime_relative() + CYP_NET_OPEN_TIMEOUT_US;

  if (is_smbp) {
    if (parse_smbp(url, &pp, err, errlen) != 0) {   /* parse wrote the reason */
      avformat_free_context(src->fmt);
      src->fmt = NULL;
      return -1;
    }

    memset(&t, 0, sizeof t);
    t.server = pp.server;
    t.share = pp.share;
    t.path = pp.path;
    t.user = pp.user[0] ? pp.user : NULL;
    t.password = pp.password[0] ? pp.password : NULL;
    t.timeout_s = 10;

    src->bridge = avio_smbp_open(&t, err, errlen);
    if (!src->bridge) {
      avformat_free_context(src->fmt);
      src->fmt = NULL;
      return -1;
    }

    src->fmt->pb = src->bridge;
    src->fmt->flags |= AVFMT_FLAG_CUSTOM_IO;   /* load-bearing — see the file header */
  }

  /* Task 5.3 (measured 2026-11-01): the demo's one-click regression got appfreeze'd on this
   * VM — a hung RTSP connect blocked the main thread ~9 s and the system's main-thread
   * freeze threshold (~6 s) killed the process mid-run.  Network opens get a bounded socket
   * timeout (µs — the tcp/tls/rtsp layers all honour "timeout") so every case reports inside
   * the window.  Local paths and the smbp bridge (its own 10 s) are untouched.
   * Task 6.3 dropped it to 2 s, the same window as the deadline above: the option alone
   * never covered DNS, and a 5 s connect already outlived the watchdog. */
  if (!is_smbp && (strncmp(url, "http", 4) == 0 || strncmp(url, "rtmp", 4) == 0 ||
                   strncmp(url, "rtsp", 4) == 0))
    av_dict_set(&opts, "timeout", "2000000", 0);

  /* url is NULL on the bridge path: the input is already open, it is just not a URL. */
  ret = avformat_open_input(&src->fmt, is_smbp ? NULL : url, NULL, &opts);
  av_dict_free(&opts);   /* unconsumed entries stay ours on every path */
  if (ret < 0) {
    if (src->open_cancelled)
      snprintf(err, errlen, "open cancelled by the caller");
    else if (src->open_timed_out)
      snprintf(err, errlen, "network open timed out after %d ms (no answer from the host)",
               CYP_NET_OPEN_TIMEOUT_US / 1000);
    else
      snprintf(err, errlen, "avformat_open_input failed (%d)", ret);
    demux_close(src);
    return -1;
  }

  ret = avformat_find_stream_info(src->fmt, NULL);
  if (ret < 0) {
    if (src->open_cancelled)
      snprintf(err, errlen, "open cancelled by the caller");
    else if (src->open_timed_out)
      snprintf(err, errlen, "network open timed out after %d ms (stream info never arrived)",
               CYP_NET_OPEN_TIMEOUT_US / 1000);
    else
      snprintf(err, errlen, "avformat_find_stream_info failed (%d)", ret);
    demux_close(src);
    return -1;
  }

  /* The open is done; the session's reads belong to the caller's loop, not to a deadline. */
  src->open_deadline_us = 0;
  src->fmt->interrupt_callback.callback = NULL;
  src->fmt->interrupt_callback.opaque = NULL;

  return 0;

fail:
  demux_close(src);   /* nothing is set yet after the FAILs above, so this is a no-op */
  return -1;
}

int demux_probe(const char *url, struct demux_info *out, char *err, size_t errlen) {
  struct demux_source src;
  int i;

  memset(out, 0, sizeof *out);
  out->duration_us = DEMUX_NO_DURATION;

  if (demux_open(url, &src, err, errlen) != 0)   /* demux_open wrote the reason */
    return -1;

  put(out->container, sizeof out->container,
      src.fmt->iformat ? src.fmt->iformat->name : NULL);
  out->duration_us = (src.fmt->duration == AV_NOPTS_VALUE)
                         ? DEMUX_NO_DURATION
                         : (long long)src.fmt->duration;

  out->nb_streams = src.fmt->nb_streams > DEMUX_MAX_STREAMS
                        ? DEMUX_MAX_STREAMS
                        : src.fmt->nb_streams;
  for (i = 0; i < (int)out->nb_streams; i++)
    fill_stream(&out->streams[i], src.fmt->streams[i]);

  demux_close(&src);
  return 0;
}
