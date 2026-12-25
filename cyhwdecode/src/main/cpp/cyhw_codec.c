/*
 * cyhw_codec.c — the OH_AVCodec video decoder in SYNCHRONOUS BUFFER MODE.
 *
 * Why synchronous mode: the player's own playback thread already knows when to feed and
 * when to draw, so callbacks would only add two more threads and a queue between them.
 * With QueryInputBuffer / QueryOutputBuffer the loop stays "read packet -> feed -> poll
 * frame -> draw", exactly the shape the software loop already has.
 *
 * The platform headers used here are the API-20+ synchronous-mode entry points
 * (OH_VideoDecoder_QueryInputBuffer / GetInputBuffer / PushInputBuffer and the output
 * counterparts).  Not registering a callback is what selects synchronous mode — the
 * Query* functions answer AV_ERR_OPERATE_NOT_PERMIT in asynchronous mode.
 *
 * Buffer-mode output layout (from OH_MD_KEY_VIDEO_STRIDE / OH_MD_KEY_VIDEO_SLICE_HEIGHT
 * docs): the Y plane starts at the buffer address; the chroma plane starts at
 * stride * sliceHeight.  For semi-planar (NV12/NV21) that one plane holds interleaved
 * pairs with row stride == Y stride and sliceHeight/2 rows; for planar YUV420P the U plane
 * starts there (stride/2 per row, sliceHeight/2 rows) and the V plane follows it.
 *
 * No FFmpeg types or symbols: this file only sees cyhwdecode.h and the platform NDK.
 */
#include "cyhwdecode.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <hilog/log.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avbuffer_info.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_averrors.h>
#include <multimedia/player_framework/native_avformat.h>

/* hilog/log.h defines LOG_DOMAIN/LOG_TAG itself; drop its defaults before setting ours. */
#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

#define HW_VERSION "cyhwdecode 1.0.0"

struct cyhw_decoder {
  OH_AVCodec *codec;
  int started;
  int eos_pushed;
  int eos_seen;
  volatile int interrupted;   /* cyhw_interrupt(): abort pending waits and fail fast */

  /* Output description, refreshed on STREAM_CHANGED (and once after start). */
  int desc_valid;
  int out_pix;                /* OH pixel format value from the platform (AV_PIXEL_FORMAT_*) */
  int pix;                    /* CYHW_PIXEL_* */
  int stride;
  int slice_h;
  int pic_w, pic_h;
  int buf_capacity;           /* of the last output buffer we looked at, for diagnostics */
  int logged_first;

  /* 10-bit (P010) -> 8-bit NV12 staging buffer.  The platform reports NV12 even for Main10
   * but hands 16-bit samples (stride = 2*width); we narrow to 8-bit here so every consumer
   * (decodeStream + the playback renderer) sees the tight 8-bit NV12 the API promises. */
  uint8_t *conv_buf;
  size_t conv_cap;
  int logged_p010;

  /* The output buffer currently handed to the caller (0 or 1; one frame per get_frame). */
  int holding;
  uint32_t held_idx;
};

static const char *mime_of(int codec) {
  switch (codec) {
    case CYHW_CODEC_HEVC: return OH_AVCODEC_MIMETYPE_VIDEO_HEVC;
    case CYHW_CODEC_AV1:  return OH_AVCODEC_MIMETYPE_VIDEO_AV1;
    case CYHW_CODEC_VP9:  return OH_AVCODEC_MIMETYPE_VIDEO_VP9;
    case CYHW_CODEC_AVC:
    default:              return OH_AVCODEC_MIMETYPE_VIDEO_AVC;
  }
}

static int pix_from_platform(int p) {
  switch (p) {
    case AV_PIXEL_FORMAT_YUVI420: return CYHW_PIXEL_YUV420P;
    case AV_PIXEL_FORMAT_NV12:    return CYHW_PIXEL_NV12;
    case AV_PIXEL_FORMAT_NV21:    return CYHW_PIXEL_NV21;
    default:                      return CYHW_PIXEL_OTHER;
  }
}

static int platform_pix_from(int pix) {
  switch (pix) {
    case CYHW_PIXEL_YUV420P: return AV_PIXEL_FORMAT_YUVI420;
    case CYHW_PIXEL_NV12:    return AV_PIXEL_FORMAT_NV12;
    case CYHW_PIXEL_NV21:    return AV_PIXEL_FORMAT_NV21;
    default:                 return -1;
  }
}

static void seterr(char *err, size_t errlen, const char *fmt, ...) {
  va_list ap;
  if (!err || errlen == 0) return;
  va_start(ap, fmt);
  vsnprintf(err, errlen, fmt, ap);
  va_end(ap);
}

const char *cyhw_version(void) {
  return HW_VERSION;
}

/* Read the output buffer's description into d.  Safe to call repeatedly; a missing key
 * keeps the previous value (or the configure hint on the very first call). */
static void refresh_desc(cyhw_decoder *d, int fallback_w, int fallback_h) {
  OH_AVFormat *desc = OH_VideoDecoder_GetOutputDescription(d->codec);
  int32_t v = 0;
  if (!desc) {
    if (!d->desc_valid) {
      d->out_pix = AV_PIXEL_FORMAT_YUVI420;
      d->pix = CYHW_PIXEL_YUV420P;
      d->stride = fallback_w;
      d->slice_h = fallback_h;
      d->pic_w = fallback_w;
      d->pic_h = fallback_h;
      d->desc_valid = 1;
    }
    return;
  }
  if (OH_AVFormat_GetIntValue(desc, OH_MD_KEY_PIXEL_FORMAT, &v)) {
    d->out_pix = (int)v;
    d->pix = pix_from_platform((int)v);
  } else if (!d->desc_valid) {
    d->pix = (d->pix ? d->pix : CYHW_PIXEL_YUV420P);
  }
  if (OH_AVFormat_GetIntValue(desc, OH_MD_KEY_VIDEO_STRIDE, &v) && v > 0)
    d->stride = (int)v;
  else if (!d->desc_valid || d->stride <= 0)
    d->stride = d->pic_w > 0 ? d->pic_w : fallback_w;
  if (OH_AVFormat_GetIntValue(desc, OH_MD_KEY_VIDEO_SLICE_HEIGHT, &v) && v > 0)
    d->slice_h = (int)v;
  else if (!d->desc_valid || d->slice_h <= 0)
    d->slice_h = d->pic_h > 0 ? d->pic_h : fallback_h;
  if (OH_AVFormat_GetIntValue(desc, OH_MD_KEY_VIDEO_PIC_WIDTH, &v) && v > 0)
    d->pic_w = (int)v;
  else if (!d->desc_valid || d->pic_w <= 0)
    d->pic_w = fallback_w;
  if (OH_AVFormat_GetIntValue(desc, OH_MD_KEY_VIDEO_PIC_HEIGHT, &v) && v > 0)
    d->pic_h = (int)v;
  else if (!d->desc_valid || d->pic_h <= 0)
    d->pic_h = fallback_h;
  d->desc_valid = 1;
  OH_AVFormat_Destroy(desc);
}

cyhw_decoder *cyhw_create(const cyhw_config *cfg, char *err, size_t errlen) {
  cyhw_decoder *d;
  const char *mime;

  if (!cfg) {
    seterr(err, errlen, "cyhw_create: null config");
    return NULL;
  }
  mime = mime_of(cfg->codec);
  d = calloc(1, sizeof *d);
  if (!d) {
    seterr(err, errlen, "cyhw_create: out of memory");
    return NULL;
  }
  d->pix = CYHW_PIXEL_YUV420P;
  d->stride = cfg->width;
  d->slice_h = cfg->height;
  d->pic_w = cfg->width;
  d->pic_h = cfg->height;

  d->codec = OH_VideoDecoder_CreateByMime(mime);
  if (!d->codec) {
    seterr(err, errlen, "create %s failed (framework returned null — no hardware decoder?)", mime);
    free(d);
    return NULL;
  }

  OH_AVFormat *fmt = OH_AVFormat_Create();
  if (!fmt) {
    seterr(err, errlen, "OH_AVFormat_Create failed");
    OH_VideoDecoder_Destroy(d->codec);
    free(d);
    return NULL;
  }
  OH_AVFormat_SetStringValue(fmt, OH_MD_KEY_CODEC_MIME, mime);
  /* Select synchronous mode: no callback may be registered, and the buffer query APIs
   * (QueryInputBuffer / QueryOutputBuffer) become the way to move data (API 20+). */
  OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
  OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_WIDTH, cfg->width);
  OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_HEIGHT, cfg->height);
  if (cfg->fps > 0)
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_FRAME_RATE, cfg->fps);
  if (cfg->max_input_size > 0)
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_MAX_INPUT_SIZE, cfg->max_input_size);
  if (cfg->pixel_format) {
    int pp = platform_pix_from(cfg->pixel_format);
    if (pp > 0)
      OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_PIXEL_FORMAT, pp);
  }
  if (cfg->extradata && cfg->extradata_size > 0) {
    /* The platform takes the container's codec-specific block (hvcC / avcC record for
     * MP4-style streams; SPS/PPS for Annex-B ones if the demuxer extracted them). */
    if (!OH_AVFormat_SetBuffer(fmt, OH_MD_KEY_CODEC_CONFIG, cfg->extradata,
                               (size_t)cfg->extradata_size))
      OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                   "hwdec: SetBuffer(CODEC_CONFIG, %{public}d bytes) refused — continuing without it",
                   cfg->extradata_size);
  }

  OH_AVErrCode r = OH_VideoDecoder_Configure(d->codec, fmt);
  OH_AVFormat_Destroy(fmt);
  if (r != AV_ERR_OK) {
    seterr(err, errlen, "Configure(%s %dx%d) failed: %d", mime, cfg->width, cfg->height, (int)r);
    OH_VideoDecoder_Destroy(d->codec);
    free(d);
    return NULL;
  }
  return d;
}

int cyhw_start(cyhw_decoder *d, char *err, size_t errlen) {
  OH_AVErrCode r;

  if (!d || !d->codec) {
    seterr(err, errlen, "cyhw_start: no decoder");
    return CYHW_ERR;
  }
  r = OH_VideoDecoder_Prepare(d->codec);
  if (r != AV_ERR_OK) {
    seterr(err, errlen, "Prepare failed: %d", (int)r);
    return CYHW_ERR;
  }
  r = OH_VideoDecoder_Start(d->codec);
  if (r != AV_ERR_OK) {
    seterr(err, errlen, "Start failed: %d", (int)r);
    return CYHW_ERR;
  }
  d->started = 1;
  refresh_desc(d, d->pic_w, d->pic_h);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "hwdec: started pix=%{public}d (platform %{public}d) %{public}dx%{public}d stride=%{public}d slice=%{public}d",
               d->pix, d->out_pix, d->pic_w, d->pic_h, d->stride, d->slice_h);
  return CYHW_OK;
}

int cyhw_feed(cyhw_decoder *d, const uint8_t *data, int size, int64_t pts_us, int key, int eos,
              char *err, size_t errlen) {
  uint32_t idx = 0;
  OH_AVBuffer *buf;
  uint8_t *addr;
  int32_t cap;
  OH_AVCodecBufferAttr attr;
  OH_AVErrCode r;

  if (!d || !d->started) {
    seterr(err, errlen, "cyhw_feed: decoder not started");
    return CYHW_ERR;
  }
  if (!eos && (!data || size <= 0)) {
    seterr(err, errlen, "cyhw_feed: empty packet");
    return CYHW_ERR;
  }
  /* Synchronous mode: wait for a free input buffer.  Bounded so a wedged decoder cannot
   * hang the caller forever. */
  int waited_us = 0;
  for (;;) {
    if (d->interrupted) {
      seterr(err, errlen, "cyhw_feed: interrupted");
      return CYHW_ERR;
    }
    r = OH_VideoDecoder_QueryInputBuffer(d->codec, &idx, 20000);
    if (r == AV_ERR_OK) break;
    if (r != AV_ERR_TRY_AGAIN_LATER) {
      if (d->interrupted) {
        seterr(err, errlen, "cyhw_feed: interrupted");
        return CYHW_ERR;
      }
      seterr(err, errlen, "QueryInputBuffer failed: %d", (int)r);
      return CYHW_ERR;
    }
    waited_us += 20000;
    if (waited_us >= 2000000) {
      seterr(err, errlen, "QueryInputBuffer timed out after 2 s");
      return CYHW_ERR;
    }
  }
  buf = OH_VideoDecoder_GetInputBuffer(d->codec, idx);
  if (!buf) {
    seterr(err, errlen, "GetInputBuffer(%u) returned null", idx);
    return CYHW_ERR;
  }
  addr = OH_AVBuffer_GetAddr(buf);
  cap = OH_AVBuffer_GetCapacity(buf);
  memset(&attr, 0, sizeof attr);
  if (eos) {
    attr.size = 0;
    attr.offset = 0;
    attr.pts = (pts_us == CYHW_PTS_NONE) ? 0 : pts_us;
    attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
    d->eos_pushed = 1;
  } else {
    if (!addr) {
      seterr(err, errlen, "input buffer %u has no app address (capacity %d)", idx, (int)cap);
      /* The buffer was checked out; push it back empty so the decoder does not deadlock. */
      attr.size = 0;
      attr.flags = AVCODEC_BUFFER_FLAGS_NONE;
      OH_AVBuffer_SetBufferAttr(buf, &attr);
      OH_VideoDecoder_PushInputBuffer(d->codec, idx);
      return CYHW_ERR;
    }
    if (size > cap) {
      seterr(err, errlen, "packet %d bytes exceeds input buffer capacity %d", size, (int)cap);
      attr.size = 0;
      attr.flags = AVCODEC_BUFFER_FLAGS_NONE;
      OH_AVBuffer_SetBufferAttr(buf, &attr);
      OH_VideoDecoder_PushInputBuffer(d->codec, idx);
      return CYHW_ERR;
    }
    memcpy(addr, data, (size_t)size);
    attr.size = size;
    attr.offset = 0;
    attr.pts = (pts_us == CYHW_PTS_NONE) ? 0 : pts_us;
    /* Always NONE, even for keyframes: a SYNC_FRAME flag makes the media service treat the
     * buffer as a new CSD boundary (and drop the frame that carries it on later IDRs —
     * measured on the device: every keyframe after the first vanished).  The decoder syncs
     * on the Annex-B start codes and parameter sets itself. */
    attr.flags = AVCODEC_BUFFER_FLAGS_NONE;
    (void)key;
  }
  r = OH_AVBuffer_SetBufferAttr(buf, &attr);
  if (r != AV_ERR_OK) {
    seterr(err, errlen, "SetBufferAttr failed: %d", (int)r);
    return CYHW_ERR;
  }
  r = OH_VideoDecoder_PushInputBuffer(d->codec, idx);
  if (r != AV_ERR_OK) {
    seterr(err, errlen, "PushInputBuffer failed: %d", (int)r);
    return CYHW_ERR;
  }
  return CYHW_OK;
}

/* P010 (16-bit LE, 10-bit MSB-aligned) -> tight 8-bit NV12/NV21: keep the high byte of each
 * sample (the top 8 of the 10 bits).  Y plane: pic_w x pic_h; chroma: interleaved, pic_w bytes
 * per row x pic_h/2 rows.  src_stride is the platform's 16-bit row stride in bytes. */
static void p010_to_nv12(uint8_t *dst, const uint8_t *src, int src_stride, long long chroma_off,
                         int w, int h) {
  for (int r = 0; r < h; r++) {
    const uint8_t *srow = src + (long long)r * src_stride;
    uint8_t *drow = dst + (long long)r * w;
    for (int c = 0; c < w; c++)
      drow[c] = srow[2 * c + 1];
  }
  uint8_t *cdst = dst + (long long)w * h;
  for (int r = 0; r < h / 2; r++) {
    const uint8_t *srow = src + chroma_off + (long long)r * src_stride;
    uint8_t *drow = cdst + (long long)r * w;
    for (int c = 0; c < w; c++)
      drow[c] = srow[2 * c + 1];
  }
}

int cyhw_get_frame(cyhw_decoder *d, cyhw_frame *out, int timeout_ms, char *err, size_t errlen) {
  uint32_t idx = 0;
  OH_AVBuffer *buf;
  OH_AVCodecBufferAttr attr;
  OH_AVErrCode r;
  uint8_t *addr;
  int32_t cap;
  long long chroma_off;

  if (!d || !d->started || !out) {
    seterr(err, errlen, "cyhw_get_frame: bad arguments");
    return CYHW_ERR;
  }
  memset(out, 0, sizeof *out);
  if (d->holding) {
    /* One outstanding frame at a time — the caller must release before asking again. */
    seterr(err, errlen, "cyhw_get_frame: previous frame not released");
    return CYHW_ERR;
  }
  if (timeout_ms < 0)
    r = OH_VideoDecoder_QueryOutputBuffer(d->codec, &idx, -1);
  else
    r = OH_VideoDecoder_QueryOutputBuffer(d->codec, &idx, (int64_t)timeout_ms * 1000);
  if (r == AV_ERR_TRY_AGAIN_LATER)
    return 0;
  if (r == AV_ERR_STREAM_CHANGED) {
    refresh_desc(d, d->pic_w, d->pic_h);
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec: stream changed pix=%{public}d %{public}dx%{public}d stride=%{public}d slice=%{public}d",
                 d->pix, d->pic_w, d->pic_h, d->stride, d->slice_h);
    return 0;
  }
  if (r != AV_ERR_OK) {
    seterr(err, errlen, "QueryOutputBuffer failed: %d", (int)r);
    return CYHW_ERR;
  }
  buf = OH_VideoDecoder_GetOutputBuffer(d->codec, idx);
  if (!buf) {
    seterr(err, errlen, "GetOutputBuffer(%u) returned null", idx);
    return CYHW_ERR;
  }
  r = OH_AVBuffer_GetBufferAttr(buf, &attr);
  if (r != AV_ERR_OK) {
    seterr(err, errlen, "GetBufferAttr failed: %d", (int)r);
    OH_VideoDecoder_FreeOutputBuffer(d->codec, idx);
    return CYHW_ERR;
  }
  if (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) {
    OH_VideoDecoder_FreeOutputBuffer(d->codec, idx);
    d->eos_seen = 1;
    out->eos = 1;
    out->pts_us = CYHW_PTS_NONE;
    return CYHW_EOS;
  }
  if (!d->desc_valid)
    refresh_desc(d, d->pic_w, d->pic_h);
  addr = OH_AVBuffer_GetAddr(buf);
  cap = OH_AVBuffer_GetCapacity(buf);
  d->buf_capacity = (int)cap;
  if (!addr) {
    seterr(err, errlen, "output buffer %u has no app address (capacity %d)", idx, (int)cap);
    OH_VideoDecoder_FreeOutputBuffer(d->codec, idx);
    return CYHW_ERR;
  }

  out->pts_us = attr.pts;
  out->width = d->pic_w;
  out->height = d->pic_h;
  out->pix_fmt = d->pix;
  out->key = (attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) ? 1 : 0;
  out->eos = 0;
  chroma_off = (long long)d->stride * (long long)d->slice_h;

  /* The platform tags Main10 output NV12 but delivers 16-bit samples (stride = 2*width).
   * Narrow to 8-bit so the API's "NV12 = 8-bit semi-planar" contract holds for every caller. */
  if ((d->pix == CYHW_PIXEL_NV12 || d->pix == CYHW_PIXEL_NV21) && d->stride >= d->pic_w * 2) {
    size_t need = (size_t)d->pic_w * d->pic_h * 3 / 2;
    if (d->conv_cap < need) {
      uint8_t *nb = realloc(d->conv_buf, need);
      if (!nb) {
        seterr(err, errlen, "p010 conversion buffer alloc failed (%zu bytes)", need);
        OH_VideoDecoder_FreeOutputBuffer(d->codec, idx);
        return CYHW_ERR;
      }
      d->conv_buf = nb;
      d->conv_cap = need;
    }
    p010_to_nv12(d->conv_buf, addr, d->stride, chroma_off, d->pic_w, d->pic_h);
    out->stride = d->pic_w;
    out->slice_height = d->pic_h;
    out->chroma_stride = d->pic_w;
    out->chroma_height = d->pic_h / 2;
    out->planes[0] = d->conv_buf;
    out->planes[1] = d->conv_buf + (long long)d->pic_w * d->pic_h;
    out->planes[2] = NULL;
    if (!d->logged_p010) {
      d->logged_p010 = 1;
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "hwdec: 10-bit P010 output narrowed to 8-bit NV12 (src stride %{public}d -> %{public}d)",
                   d->stride, d->pic_w);
    }
  } else {
    out->stride = d->stride;
    out->slice_height = d->slice_h;
    switch (d->pix) {
      case CYHW_PIXEL_NV12:
      case CYHW_PIXEL_NV21:
        out->planes[0] = addr;
        out->planes[1] = addr + chroma_off;
        out->planes[2] = NULL;
        out->chroma_stride = d->stride;
        out->chroma_height = d->slice_h / 2;
        break;
      case CYHW_PIXEL_YUV420P:
      default: {
        long long u_bytes = (long long)(d->stride / 2) * (long long)(d->slice_h / 2);
        out->planes[0] = addr;
        out->planes[1] = addr + chroma_off;
        out->planes[2] = addr + chroma_off + u_bytes;
        out->chroma_stride = d->stride / 2;
        out->chroma_height = d->slice_h / 2;
        break;
      }
    }
  }
  out->priv = (void *)(uintptr_t)idx;
  d->holding = 1;
  d->held_idx = idx;

  if (!d->logged_first) {
    d->logged_first = 1;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hwdec: first frame pts=%{public}lld pix=%{public}d %{public}dx%{public}d stride=%{public}d slice=%{public}d chroma_stride=%{public}d cap=%{public}d size=%{public}d key=%{public}d",
                 (long long)attr.pts, d->pix, d->pic_w, d->pic_h, d->stride, d->slice_h,
                 out->chroma_stride, (int)cap, (int)attr.size, out->key);
  }
  return 1;
}

void cyhw_release_frame(cyhw_decoder *d, cyhw_frame *f) {
  uint32_t idx;
  if (!d || !d->codec || !f || !d->holding)
    return;
  idx = (uint32_t)(uintptr_t)f->priv;
  (void)idx;
  OH_VideoDecoder_FreeOutputBuffer(d->codec, d->held_idx);
  d->holding = 0;
  f->priv = NULL;
}

void cyhw_interrupt(cyhw_decoder *d) {
  if (d)
    d->interrupted = 1;
}

int cyhw_flush(cyhw_decoder *d, char *err, size_t errlen) {
  OH_AVErrCode r;
  if (!d || !d->started) {
    seterr(err, errlen, "cyhw_flush: decoder not started");
    return CYHW_ERR;
  }
  d->interrupted = 0;
  if (d->holding) {
    OH_VideoDecoder_FreeOutputBuffer(d->codec, d->held_idx);
    d->holding = 0;
  }
  r = OH_VideoDecoder_Flush(d->codec);
  if (r != AV_ERR_OK) {
    seterr(err, errlen, "Flush failed: %d", (int)r);
    return CYHW_ERR;
  }
  /* OH_AVCodec leaves a flushed codec in the prepared state — it must be started again
   * before the next QueryInputBuffer (measured on the emulator: without this the next feed
   * failed with AV_ERR_INVALID_STATE 8 and the playback seek dropped to software). */
  r = OH_VideoDecoder_Start(d->codec);
  if (r != AV_ERR_OK) {
    seterr(err, errlen, "Start after Flush failed: %d", (int)r);
    return CYHW_ERR;
  }
  d->eos_pushed = 0;
  d->eos_seen = 0;
  d->logged_first = 0;
  return CYHW_OK;
}

void cyhw_destroy(cyhw_decoder *d) {
  if (!d)
    return;
  if (d->codec) {
    if (d->holding) {
      OH_VideoDecoder_FreeOutputBuffer(d->codec, d->held_idx);
      d->holding = 0;
    }
    if (d->started) {
      OH_VideoDecoder_Stop(d->codec);
      d->started = 0;
    }
    OH_VideoDecoder_Destroy(d->codec);
    d->codec = NULL;
  }
  free(d->conv_buf);
  free(d);
}