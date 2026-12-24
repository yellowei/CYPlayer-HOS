/*
 * hw_backend.c — the hardware decode client for decode_stream()'s hw ask.
 *
 * Replaces the old callback-based decode_hw.c.  The decoder itself now lives in the
 * separate @cy/harmonyos-hwdecode package and is driven in SYNCHRONOUS buffer mode: this
 * producer thread reads packets with FFmpeg's demuxer, calls cyhw_feed(), then polls
 * cyhw_get_frame() and pushes the same fixed-size decode_frame records the software path
 * pushes through decode_internal.h's queue.
 *
 * Reported fields (the hardware contract the HwDecode test compares):
 *   pts_us, key, width, height — yes;  pix_fmt — the hardware decoder's own layout (nv12 /
 *   yuv420p), not comparable with the software baseline;  duration_us / pict_type — not
 *   available from the platform decoder, left 0 / empty.
 */
#include "hw_backend.h"
#include "hw_bridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

#include <libavformat/avformat.h>
#include <libavcodec/codec_id.h>
#include <libavcodec/codec_par.h>
#include <libavcodec/packet.h>
#include <libavutil/avutil.h>
#include <libavutil/mathematics.h>
#include <libavutil/pixfmt.h>
#include <libavutil/rational.h>

struct hw_decoder {
  struct decode_queue *q;
  struct demux_source *src;
  int stream_index;
  struct cyhw_decoder *dec;
  const struct cyhw_api *api;
  volatile int stop;
  int failed;
  int logged_frames;
  /* Annex-B conversion state (platform decoder only accepts start-code NAL units). */
  int lp_input;              /* packets are length-prefixed (avcC / hvcC extradata present) */
  int nal_len_size;          /* 1..4, from the container's avcC / hvcC record */
  uint8_t *cfg;              /* Annex-B SPS/PPS (VPS for HEVC), prepended to the first keyframe */
  int cfg_len;
  int cfg_sent;              /* the decoder got its in-band parameter sets */
  /* Key flags: output buffers do not carry SYNC_FRAME on this platform, so remember the pts
   * of every key packet we fed (pts identifies the frame even with B-frame reordering). */
  int64_t key_pts[256];
  int nkey_pts;
  uint8_t *pktbuf;           /* scratch for the converted access unit */
  int pktcap;
  pthread_t tid;
};

static void note_key_pts(struct hw_decoder *d, int64_t pts_us) {
  if (pts_us == CYHW_PTS_NONE)
    return;
  if (d->nkey_pts == (int)(sizeof d->key_pts / sizeof d->key_pts[0])) {
    memmove(d->key_pts, d->key_pts + 1, sizeof(d->key_pts) - sizeof(d->key_pts[0]));
    d->nkey_pts--;
  }
  d->key_pts[d->nkey_pts++] = pts_us;
}

static int is_key_pts(const struct hw_decoder *d, int64_t pts_us) {
  int i;
  for (i = 0; i < d->nkey_pts; i++) {
    if (d->key_pts[i] == pts_us)
      return 1;
  }
  return 0;
}

static const char *pixfmt_name(int pix) {
  switch (pix) {
    case CYHW_PIXEL_NV12: return "nv12";
    case CYHW_PIXEL_NV21: return "nv21";
    case CYHW_PIXEL_YUV420P: return "yuv420p";
    default: return "other";
  }
}

/* Convert the demuxer's packet pts (stream time base) to microseconds, the unit the
 * platform decoder's buffer attr uses. */
static int64_t packet_pts_us(const AVStream *st, const AVPacket *pkt) {
  static const AVRational us = { 1, 1000000 };
  if (pkt->pts == AV_NOPTS_VALUE)
    return CYHW_PTS_NONE;
  return (int64_t)av_rescale_q(pkt->pts, st->time_base, us);
}

/* ---- Annex-B conversion ---------------------------------------------------------------
 * OH_AVCodec takes Annex-B access units only (start-code separated NAL units), while an MP4
 * demuxer hands out AVCC/HVCC packets: every NAL prefixed by a length field and SPS/PPS kept
 * in the codec's extradata record (avcC / hvcC). These helpers turn both into Annex-B; an
 * Annex-B source (MPEG-TS) passes through untouched. */

struct nalbuf {
  uint8_t *p;
  int len;
  int cap;
};

static int nalbuf_put(struct nalbuf *b, const void *src, int n) {
  if (n <= 0)
    return 0;
  if (b->len + n > b->cap) {
    int cap = b->cap ? b->cap : 4096;
    uint8_t *np;
    while (cap < b->len + n)
      cap *= 2;
    np = realloc(b->p, (size_t)cap);
    if (!np)
      return -1;
    b->p = np;
    b->cap = cap;
  }
  memcpy(b->p + b->len, src, (size_t)n);
  b->len += n;
  return 0;
}

static int nalbuf_startcode(struct nalbuf *b) {
  static const uint8_t sc[4] = { 0, 0, 0, 1 };
  return nalbuf_put(b, sc, 4);
}

static int is_annexb(const uint8_t *p, int n) {
  if (n >= 4 && p[0] == 0 && p[1] == 0 && p[2] == 0 && p[3] == 1)
    return 1;
  if (n >= 3 && p[0] == 0 && p[1] == 0 && p[2] == 1)
    return 1;
  return 0;
}

/* Build Annex-B parameter sets from an avcC / hvcC record into b (caller-owned buffer).
 * Returns 0 on success, -1 on malformed input.  A record that is already Annex-B (or empty)
 * is copied verbatim. */
static int build_annexb_config(int codec, const uint8_t *ed, int eds, struct nalbuf *b) {
  int off, n, i, j;

  if (!ed || eds <= 0)
    return 0;
  if (is_annexb(ed, eds))
    return nalbuf_put(b, ed, eds);
  if (codec == CYHW_CODEC_AVC) {
    if (eds < 7 || ed[0] != 1)
      return 0;
    off = 5;
    n = ed[off++] & 0x1f;
    for (i = 0; i < n; i++) {
      int l;
      if (off + 2 > eds)
        return -1;
      l = (ed[off] << 8) | ed[off + 1];
      off += 2;
      if (off + l > eds)
        return -1;
      if (nalbuf_startcode(b) < 0 || nalbuf_put(b, ed + off, l) < 0)
        return -1;
      off += l;
    }
    if (off >= eds)
      return 0;
    n = ed[off++];
    for (i = 0; i < n; i++) {
      int l;
      if (off + 2 > eds)
        return -1;
      l = (ed[off] << 8) | ed[off + 1];
      off += 2;
      if (off + l > eds)
        return -1;
      if (nalbuf_startcode(b) < 0 || nalbuf_put(b, ed + off, l) < 0)
        return -1;
      off += l;
    }
    return 0;
  }
  if (codec == CYHW_CODEC_HEVC) {
    if (eds < 23 || ed[0] != 1)
      return 0;
    n = ed[22];
    off = 23;
    for (i = 0; i < n; i++) {
      int type, cnt;
      if (off + 3 > eds)
        return -1;
      type = ed[off] & 0x3f;
      off++;
      cnt = (ed[off] << 8) | ed[off + 1];
      off += 2;
      for (j = 0; j < cnt; j++) {
        int l;
        if (off + 2 > eds)
          return -1;
        l = (ed[off] << 8) | ed[off + 1];
        off += 2;
        if (off + l > eds)
          return -1;
        if (type == 32 || type == 33 || type == 34) {
          if (nalbuf_startcode(b) < 0 || nalbuf_put(b, ed + off, l) < 0)
            return -1;
        }
        off += l;
      }
    }
    return 0;
  }
  return 0;
}

/* Convert one demuxer packet into Annex-B in `out`.  Returns the converted length, or -1
 * when the length-prefixed data is malformed.
 *
 * lp_input says which form the packets are in, and it comes from the container's extradata
 * (avcC / hvcC present => length-prefixed), NOT from sniffing the first bytes: a 4-byte length
 * field of 0x00000183 begins with 00 00 01 and looks exactly like a start code — sniffing it
 * passed one packet in 256 through unconverted and the decoder dropped those frames. */
static int to_annexb(int lp_input, int nal_len_size, const uint8_t *cfg, int cfg_len,
                     const uint8_t *data, int size, int prepend, struct nalbuf *out) {
  int off = 0;

  out->len = 0;
  if (size <= 0)
    return 0;
  if (!lp_input) {
    if (prepend && cfg && cfg_len > 0) {
      if (nalbuf_put(out, cfg, cfg_len) < 0)
        return -1;
    }
    return nalbuf_put(out, data, size) < 0 ? -1 : out->len;
  }
  if (prepend && cfg && cfg_len > 0) {
    if (nalbuf_put(out, cfg, cfg_len) < 0)
      return -1;
  }
  if (nal_len_size < 1 || nal_len_size > 4)
    nal_len_size = 4;
  while (off + nal_len_size <= size) {
    uint32_t l = 0;
    int k;
    for (k = 0; k < nal_len_size; k++)
      l = (l << 8) | data[off + k];
    off += nal_len_size;
    if (l == 0 || (int64_t)off + (int64_t)l > size)
      return -1;
    if (nalbuf_startcode(out) < 0 || nalbuf_put(out, data + off, (int)l) < 0)
      return -1;
    off += (int)l;
  }
  if (off != size)
    return -1;
  return out->len;
}

/* Drain whatever decoded frames are ready.  wait_ms = 0 polls; > 0 blocks for outputs
 * (the EOS drain loop uses 50 ms steps so stop stays responsive).
 * Returns 1 to keep going, 0 on EOS, -1 on decoder error. */
static int hw_drain(struct hw_decoder *d, int wait_ms) {
  for (;;) {
    cyhw_frame fr;
    char err[160];
    int r;

    if (d->stop)
      return 0;
    memset(&fr, 0, sizeof fr);
    r = d->api->get_frame(d->dec, &fr, wait_ms, err, sizeof err);
    if (r == 1) {
      struct decode_frame rec;
      memset(&rec, 0, sizeof rec);
      rec.pts_us = (fr.pts_us == CYHW_PTS_NONE) ? DECODE_NO_PTS : fr.pts_us;
      rec.duration_us = 0;
      /* Output attrs carry no key flag on this platform: answer from the fed key packets. */
      rec.key = (fr.pts_us != CYHW_PTS_NONE && is_key_pts(d, fr.pts_us)) ? 1 : 0;
      rec.width = fr.width;
      rec.height = fr.height;
      snprintf(rec.pix_fmt, sizeof rec.pix_fmt, "%s", pixfmt_name(fr.pix_fmt));
      if (d->logged_frames < 3) {
        d->logged_frames++;
        OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                     "hwdec backend: frame[%{public}d] pts=%{public}lld %{public}dx%{public}d key=%{public}d pix=%{public}s stride=%{public}d slice=%{public}d cap=%{public}d",
                     d->logged_frames - 1, (long long)fr.pts_us, fr.width, fr.height, rec.key,
                     rec.pix_fmt, fr.stride, fr.slice_height, fr.chroma_stride);
      }
      d->api->release_frame(d->dec, &fr);
      dq_push(d->q, &rec);
      if (wait_ms > 0)
        wait_ms = 50;
      continue;
    }
    if (r == 0) {
      if (wait_ms <= 0)
        return 1;
      continue;
    }
    if (r == CYHW_EOS)
      return 0;
    if (d->stop)
      return 0;
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                 "hwdec backend: get_frame failed: %{public}s", err[0] ? err : "?");
    d->failed = 1;
    return -1;
  }
}

static void *hw_thread(void *opaque) {
  struct hw_decoder *d = opaque;
  const AVStream *st = d->src->fmt->streams[d->stream_index];
  AVPacket *pkt = av_packet_alloc();
  int eof = 0;
  int64_t last_pts = 0;
  char err[160];

  if (!pkt) {
    d->failed = 1;
    dq_eof(d->q);
    return NULL;
  }

  while (!d->stop && !eof) {
    int ret = av_read_frame(d->src->fmt, pkt);
    int64_t pts_us;
    int key, fr_ret;

    if (ret < 0) {
      eof = 1;
      break;
    }
    if (pkt->stream_index != d->stream_index) {
      av_packet_unref(pkt);
      continue;
    }
    pts_us = packet_pts_us(st, pkt);
    if (pts_us != CYHW_PTS_NONE)
      last_pts = pts_us;
    key = (pkt->flags & AV_PKT_FLAG_KEY) ? 1 : 0;
    {
      /* Hand the decoder Annex-B, never the container's length-prefixed form.  The parameter
       * sets ride with the FIRST keyframe only — repeating them on later IDRs made this
       * decoder drop those frames (measured: 100-frame H.264 → 97 frames). */
      int prepend = key && !d->cfg_sent;
      struct nalbuf ab = { d->pktbuf, 0, d->pktcap };
      int nb = to_annexb(d->lp_input, d->nal_len_size, d->cfg, d->cfg_len, pkt->data, pkt->size,
                         prepend, &ab);
      d->pktbuf = ab.p;
      d->pktcap = ab.cap;
      if (nb < 0) {
        if (d->stop) {
          av_packet_unref(pkt);
          break;
        }
        OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                     "hwdec backend: packet at pts %{public}lld is not valid AVCC/HVCC (size %{public}d)",
                     (long long)pts_us, pkt->size);
        d->failed = 1;
        av_packet_unref(pkt);
        break;
      }
      err[0] = '\0';
      if (d->api->feed(d->dec, nb > 0 ? d->pktbuf : NULL, nb, pts_us, key, 0, err, sizeof err) != CYHW_OK) {
        /* A stop (consumer reached its cap) interrupts the feed on purpose — not a failure. */
        if (d->stop) {
          av_packet_unref(pkt);
          break;
        }
        OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                     "hwdec backend: feed failed (pts %{public}lld size %{public}d): %{public}s",
                     (long long)pts_us, nb, err[0] ? err : "?");
        d->failed = 1;
        av_packet_unref(pkt);
        break;
      }
      if (prepend)
        d->cfg_sent = 1;
      if (key)
        note_key_pts(d, pts_us);
    }
    av_packet_unref(pkt);
    fr_ret = hw_drain(d, 0);
    if (fr_ret <= 0) {
      eof = 1;
      break;
    }
  }

  /* End of stream: queue the EOS marker and wait for the decoder to drain every remaining
   * frame.  Skip when stopping early (the consumer reached its cap). */
  if (!d->stop && !d->failed) {
    err[0] = '\0';
    if (d->api->feed(d->dec, NULL, 0, last_pts, 0, 1, err, sizeof err) == CYHW_OK) {
      if (hw_drain(d, 50) >= 0)
        OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "hwdec backend: drained to EOS");
    } else {
      OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                   "hwdec backend: EOS feed refused: %{public}s", err[0] ? err : "?");
    }
  }

  av_packet_free(&pkt);
  dq_eof(d->q);
  return NULL;
}

int hw_backend_open(struct hw_decoder **out, struct decode_queue *q, struct demux_source *src,
                    int stream_index) {
  const struct cyhw_api *api = hw_api();
  const AVStream *st;
  const AVCodecParameters *par;
  cyhw_config cfg;
  struct cyhw_decoder *dec;
  struct hw_decoder *d;
  AVPacket *probe;
  struct nalbuf ab = { 0, 0, 0 };
  int nal_len_size = 4;
  int lp_input = 0;
  char err[200];
  int codec, probed = 0, probe_size = 0, probe_key = 0;
  int64_t probe_pts = CYHW_PTS_NONE;

  *out = NULL;
  if (!api) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec backend: libcyhwdecode.so not available — falling back to software");
    return 0;
  }
  st = src->fmt->streams[stream_index];
  par = st->codecpar;
  if (par->codec_id == AV_CODEC_ID_H264)
    codec = CYHW_CODEC_AVC;
  else if (par->codec_id == AV_CODEC_ID_H265)
    codec = CYHW_CODEC_HEVC;
  else
    return 0;

  memset(&cfg, 0, sizeof cfg);
  cfg.codec = codec;
  cfg.width = par->width > 0 ? par->width : 1920;
  cfg.height = par->height > 0 ? par->height : 1080;
  cfg.fps = (int)(av_q2d(st->avg_frame_rate) + 0.5);
  /* The platform decoder only takes Annex-B.  Convert the container's avcC / hvcC record to
   * start-code separated parameter sets and mirror the NAL length-field width per packet. */
  if (par->extradata && par->extradata_size > 0) {
    if (codec == CYHW_CODEC_AVC && par->extradata_size >= 7 && par->extradata[0] == 1) {
      lp_input = 1;
      nal_len_size = (par->extradata[4] & 3) + 1;
    } else if (codec == CYHW_CODEC_HEVC && par->extradata_size >= 23 && par->extradata[0] == 1) {
      lp_input = 1;
      nal_len_size = (par->extradata[21] & 3) + 1;
    }
  }
  if (build_annexb_config(codec, par->extradata, par->extradata_size, &ab) < 0) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec backend: extradata is not a valid avcC/hvcC record — falling back to software");
    free(ab.p);
    return 0;
  }
  if (ab.len > 0) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec backend: extradata -> Annex-B %{public}d bytes (nal length size %{public}d)",
                 ab.len, nal_len_size);
    cfg.extradata = ab.p;
    cfg.extradata_size = ab.len;
  } else {
    cfg.extradata = par->extradata;
    cfg.extradata_size = par->extradata_size > 0 ? par->extradata_size : 0;
  }
  cfg.max_input_size = 8 * 1024 * 1024;

  err[0] = '\0';
  dec = api->create(&cfg, err, sizeof err);
  if (!dec) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec backend: create failed — falling back to software (%{public}s)",
                 err[0] ? err : "?");
    free(ab.p);
    return 0;
  }
  err[0] = '\0';
  if (api->start(dec, err, sizeof err) != CYHW_OK) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec backend: start failed — falling back to software (%{public}s)",
                 err[0] ? err : "?");
    api->destroy(dec);
    free(ab.p);
    return 4;
  }

  /* First-buffer probe: the stream's first video packet must fit an app-addressable input
   * buffer and be accepted.  A failure here is the init-time answer the old backend's probe
   * gave (the emulator's AVC decoder answered NULL addresses); the packet is consumed, so
   * the caller rewinds the demuxer before the software run (HW_STEP_BUFFERS). */
  probe = av_packet_alloc();
  if (!probe) {
    api->destroy(dec);
    free(ab.p);
    return -2;
  }
  for (;;) {
    int ret = av_read_frame(src->fmt, probe);
    int nb, pkey;
    struct nalbuf pb = { 0, 0, 0 };
    if (ret < 0)
      break;
    if (probe->stream_index != stream_index) {
      av_packet_unref(probe);
      continue;
    }
    pkey = (probe->flags & AV_PKT_FLAG_KEY) ? 1 : 0;
    nb = to_annexb(lp_input, nal_len_size, ab.p, ab.len, probe->data, probe->size, pkey, &pb);
    if (nb < 0) {
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "hwdec backend: first packet is not valid AVCC/HVCC — falling back to software");
      free(pb.p);
      av_packet_unref(probe);
      av_packet_free(&probe);
      api->destroy(dec);
      free(ab.p);
      return HW_STEP_BUFFERS;
    }
    err[0] = '\0';
    if (api->feed(dec, nb > 0 ? pb.p : NULL, nb, packet_pts_us(st, probe),
                  pkey, 0, err, sizeof err) != CYHW_OK) {
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "hwdec backend: first-buffer probe failed — falling back to software (%{public}s)",
                   err[0] ? err : "?");
      free(pb.p);
      av_packet_unref(probe);
      av_packet_free(&probe);
      api->destroy(dec);
      free(ab.p);
      return HW_STEP_BUFFERS;
    }
    probed = 1;
    probe_size = nb;
    probe_key = pkey;
    probe_pts = packet_pts_us(st, probe);
    free(pb.p);
    av_packet_unref(probe);
    break;
  }
  av_packet_free(&probe);
  if (!probed) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec backend: no video packet to probe — falling back to software");
    api->destroy(dec);
    free(ab.p);
    return HW_STEP_BUFFERS;
  }

  d = calloc(1, sizeof *d);
  if (!d) {
    api->destroy(dec);
    free(ab.p);
    return -2;
  }
  d->q = q;
  d->src = src;
  d->stream_index = stream_index;
  d->dec = dec;
  d->api = api;
  d->lp_input = lp_input;
  d->nal_len_size = nal_len_size;
  d->cfg = ab.p;
  d->cfg_len = ab.len;
  d->cfg_sent = probe_key ? 1 : 0;      /* the probe packet carried the parameter sets */
  if (probe_key)
    note_key_pts(d, probe_pts);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "hwdec backend: ready (%{public}s, %{public}dx%{public}d, probed first packet %{public}d bytes)",
               api->version ? api->version() : "?", cfg.width, cfg.height, probe_size);
  *out = d;
  return -1;
}

int hw_backend_start(struct hw_decoder *d) {
  if (!d)
    return -1;
  if (pthread_create(&d->tid, NULL, hw_thread, d) != 0) {
    d->api->destroy(d->dec);
    dq_eof(d->q);
    free(d->cfg);
    free(d->pktbuf);
    free(d);
    return -1;
  }
  return 0;
}

int hw_backend_failed(struct hw_decoder *d) {
  return d ? d->failed : 0;
}

void hw_backend_stop(struct hw_decoder *d) {
  if (!d)
    return;
  d->stop = 1;
  /* Wake a feed blocked waiting for an input buffer so join does not wait out its timeout. */
  if (d->dec && d->api && d->api->interrupt)
    d->api->interrupt(d->dec);
}

void hw_backend_join(struct hw_decoder *d) {
  if (!d)
    return;
  pthread_join(d->tid, NULL);
  if (d->dec)
    d->api->destroy(d->dec);
  free(d->cfg);
  free(d->pktbuf);
  free(d);
}
/* ---- synchronous playback client (hw_backend.h) --------------------------------------- */

struct hw_play {
  struct cyhw_decoder *dec;
  const struct cyhw_api *api;
  AVRational tb;                 /* the stream's time base (packet pts -> us) */
  int failed;
  int lp_input, nal_len_size;
  uint8_t *cfg;                  /* Annex-B parameter sets for the first keyframe */
  int cfg_len;
  int cfg_sent;
  int64_t key_pts[256];          /* pts of key packets fed (output attrs carry no key flag) */
  int nkey_pts;
  uint8_t *pktbuf;
  int pktcap;
  struct cyhw_frame held;        /* the output buffer behind the last returned frame */
  int has_held;
};

static void play_note_key(struct hw_play *h, int64_t pts_us) {
  if (pts_us == CYHW_PTS_NONE)
    return;
  if (h->nkey_pts == (int)(sizeof h->key_pts / sizeof h->key_pts[0])) {
    memmove(h->key_pts, h->key_pts + 1, sizeof(h->key_pts) - sizeof(h->key_pts[0]));
    h->nkey_pts--;
  }
  h->key_pts[h->nkey_pts++] = pts_us;
}

static int play_is_key(const struct hw_play *h, int64_t pts_us) {
  int i;
  for (i = 0; i < h->nkey_pts; i++) {
    if (h->key_pts[i] == pts_us)
      return 1;
  }
  return 0;
}

/* avcC/hvcC extradata means the packets are length-prefixed; anything else is Annex-B. */
static void play_extradata_info(const AVCodecParameters *par, int codec, int *lp, int *nls) {
  *lp = 0;
  *nls = 4;
  if (par->extradata && par->extradata_size > 0) {
    if (codec == CYHW_CODEC_AVC && par->extradata_size >= 7 && par->extradata[0] == 1) {
      *lp = 1;
      *nls = (par->extradata[4] & 3) + 1;
    } else if (codec == CYHW_CODEC_HEVC && par->extradata_size >= 23 && par->extradata[0] == 1) {
      *lp = 1;
      *nls = (par->extradata[21] & 3) + 1;
    }
  }
}

int hw_play_eligible(const struct AVStream *st) {
  const AVCodecParameters *par;

  if (!st || !st->codecpar)
    return 0;
  par = st->codecpar;
  if (par->codec_id != AV_CODEC_ID_H264 && par->codec_id != AV_CODEC_ID_H265)
    return 0;
  /* Hardware buffer mode is an 8/10-bit 4:2:0 path.  4:4:4 / RGB profile streams (the golden
   * H.264 High 4:4:4 and HEVC Rext fixtures) stay on software from the start. */
  switch (par->format) {
    case AV_PIX_FMT_YUV420P:
    case AV_PIX_FMT_YUVJ420P:
    case AV_PIX_FMT_YUV420P10LE:
    case AV_PIX_FMT_YUV420P12LE:
    case AV_PIX_FMT_NONE:   /* container did not say — let the decoder try */
      return 1;
    default:
      return 0;
  }
}

int hw_play_open(struct hw_play **out, const struct AVStream *st) {
  const struct cyhw_api *api = hw_api();
  const AVCodecParameters *par;
  cyhw_config cfg;
  struct cyhw_decoder *dec;
  struct hw_play *h;
  struct nalbuf ab = { 0, 0, 0 };
  int codec, lp, nls;
  char err[200];

  *out = NULL;
  if (!api)
    return -1;
  par = st->codecpar;
  if (par->codec_id == AV_CODEC_ID_H264)
    codec = CYHW_CODEC_AVC;
  else if (par->codec_id == AV_CODEC_ID_H265)
    codec = CYHW_CODEC_HEVC;
  else
    return -1;

  memset(&cfg, 0, sizeof cfg);
  cfg.codec = codec;
  cfg.width = par->width > 0 ? par->width : 1920;
  cfg.height = par->height > 0 ? par->height : 1080;
  cfg.fps = (int)(av_q2d(st->avg_frame_rate) + 0.5);
  play_extradata_info(par, codec, &lp, &nls);
  if (build_annexb_config(codec, par->extradata, par->extradata_size, &ab) < 0) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec play: extradata is not a valid avcC/hvcC record — software decode stays");
    free(ab.p);
    return -1;
  }
  if (ab.len > 0) {
    cfg.extradata = ab.p;
    cfg.extradata_size = ab.len;
  } else if (par->extradata_size > 0) {
    cfg.extradata = par->extradata;
    cfg.extradata_size = par->extradata_size;
  }
  cfg.max_input_size = 8 * 1024 * 1024;

  err[0] = '\0';
  dec = api->create(&cfg, err, sizeof err);
  if (!dec) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec play: create failed — software decode stays (%{public}s)", err[0] ? err : "?");
    free(ab.p);
    return -1;
  }
  err[0] = '\0';
  if (api->start(dec, err, sizeof err) != CYHW_OK) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec play: start failed — software decode stays (%{public}s)", err[0] ? err : "?");
    api->destroy(dec);
    free(ab.p);
    return -1;
  }

  h = calloc(1, sizeof *h);
  if (!h) {
    api->destroy(dec);
    free(ab.p);
    return -1;
  }
  h->dec = dec;
  h->api = api;
  h->tb = st->time_base;
  h->lp_input = lp;
  h->nal_len_size = nls;
  h->cfg = ab.p;
  h->cfg_len = ab.len;
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "hwdec play: ready (%{public}s, %{public}dx%{public}d @%{public}d fps, nal len %{public}d, lp %{public}d)",
               api->version ? api->version() : "?", cfg.width, cfg.height, cfg.fps, nls, lp);
  *out = h;
  return 0;
}

int hw_play_send(struct hw_play *h, const struct AVPacket *pkt) {
  static const AVRational us = { 1, 1000000 };
  int64_t pts_us;
  int key, prepend, nb;
  struct nalbuf ab;
  char err[200];

  if (!h || h->failed || !pkt)
    return -1;
  pts_us = (pkt->pts == AV_NOPTS_VALUE) ? CYHW_PTS_NONE
                                       : (int64_t)av_rescale_q(pkt->pts, h->tb, us);
  key = (pkt->flags & AV_PKT_FLAG_KEY) ? 1 : 0;
  prepend = key && !h->cfg_sent;
  ab.p = h->pktbuf;
  ab.len = 0;
  ab.cap = h->pktcap;
  nb = to_annexb(h->lp_input, h->nal_len_size, h->cfg, h->cfg_len, pkt->data, pkt->size,
                 prepend, &ab);
  h->pktbuf = ab.p;
  h->pktcap = ab.cap;
  if (nb < 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                 "hwdec play: packet at pts %{public}lld is not valid AVCC/HVCC (size %{public}d)",
                 (long long)pts_us, pkt->size);
    h->failed = 1;
    return -1;
  }
  err[0] = '\0';
  if (h->api->feed(h->dec, nb > 0 ? h->pktbuf : NULL, nb, pts_us, key, 0, err, sizeof err) != CYHW_OK) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                 "hwdec play: feed failed (pts %{public}lld, %{public}d bytes, key %{public}d, %{public}s)",
                 (long long)pts_us, nb, key, err[0] ? err : "?");
    h->failed = 1;
    return -1;
  }
  if (prepend)
    h->cfg_sent = 1;
  if (key)
    play_note_key(h, pts_us);
  return 0;
}

int hw_play_recv(struct hw_play *h, struct hw_play_frame *out, int timeout_ms) {
  cyhw_frame fr;
  char err[200];
  int r;

  if (!h || h->failed || !out)
    return -1;
  /* The decoder allows one held output buffer at a time: return the previous frame before
   * asking for the next.  Callers that need the last frame stable for redraws keep their own
   * copy (playback.c does) — the plane pointers below are only valid until the next call. */
  if (h->has_held) {
    h->api->release_frame(h->dec, &h->held);
    h->has_held = 0;
  }
  memset(&fr, 0, sizeof fr);
  r = h->api->get_frame(h->dec, &fr, timeout_ms, err, sizeof err);
  if (r == 1) {
    memset(out, 0, sizeof *out);
    out->pts_us = fr.pts_us;
    out->width = fr.width;
    out->height = fr.height;
    out->stride = fr.stride;
    out->chroma_stride = fr.chroma_stride;
    out->pix = fr.pix_fmt;
    out->y = fr.planes[0];
    out->u = fr.planes[1];
    out->v = fr.planes[2];
    out->key = (fr.pts_us != CYHW_PTS_NONE && play_is_key(h, fr.pts_us)) ? 1 : 0;
    h->held = fr;
    h->has_held = 1;
    return 1;
  }
  if (r == 0)
    return 0;
  if (r == CYHW_EOS)
    return 2;
  OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
               "hwdec play: get_frame failed: %{public}s", err[0] ? err : "?");
  h->failed = 1;
  return -1;
}

int hw_play_eos(struct hw_play *h) {
  char err[200];

  if (!h || h->failed)
    return -1;
  err[0] = '\0';
  if (h->api->feed(h->dec, NULL, 0, CYHW_PTS_NONE, 0, 1, err, sizeof err) != CYHW_OK) {
    OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                 "hwdec play: EOS feed refused: %{public}s", err[0] ? err : "?");
    return -1;
  }
  return 0;
}

int hw_play_flush(struct hw_play *h) {
  char err[200];

  if (!h || h->failed)
    return -1;
  if (h->has_held) {
    h->api->release_frame(h->dec, &h->held);
    h->has_held = 0;
  }
  err[0] = '\0';
  if (h->api->flush(h->dec, err, sizeof err) != CYHW_OK) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                 "hwdec play: flush failed: %{public}s", err[0] ? err : "?");
    h->failed = 1;
    return -1;
  }
  h->cfg_sent = 0;   /* the post-seek keyframe carries the parameter sets again */
  h->nkey_pts = 0;
  return 0;
}

int hw_play_failed(struct hw_play *h) {
  return h ? h->failed : 1;
}

void hw_play_close(struct hw_play *h) {
  if (!h)
    return;
  if (h->has_held && h->dec && h->api) {
    h->api->release_frame(h->dec, &h->held);
    h->has_held = 0;
  }
  if (h->dec && h->api)
    h->api->destroy(h->dec);
  free(h->cfg);
  free(h->pktbuf);
  free(h);
}
