/*
 * The OH_AVCodec backend — task 2.3 / design D6: the hardware half of the decode layer, for
 * h264 and h265 only (D6 names exactly those two).  It produces the same frame records through
 * the same queue + window policy as the software backend (decode_internal.h), because the window
 * is a property of the pipeline, not of the decoder.
 *
 * WHAT THIS PATH CAN HONESTLY REPORT per frame, and it is the reason the 2.3 test compares only
 * a subset (verified against the installed SDK headers, 2026-10-23):
 *   - pts        : the output buffer's attr echoes the pts we set on the input — and the NDK's
 *                  attr pts is ALREADY in microseconds (native_avbuffer_info.h), so no rescale;
 *                  the producer converts the packet's stream-tb pts to µs on the way in, which
 *                  is the same conversion the software path does (decode.c).
 *   - key        : AVCODEC_BUFFER_FLAGS_SYNC_FRAME — the header says in so many words "The buffer
 *                  contains key frames."
 *   - width/height/pix_fmt : from the stream-changed format.  pix_fmt will NOT match the
 *                  software path (the hardware decoder's own output format — NV12 etc. — is not
 *                  the software decoder's yuv420p), so the test does not compare it here.
 *   - duration   : NOT AVAILABLE — the attr is pts/size/offset/flags, no duration field.
 *   - pict_type  : NOT AVAILABLE.
 * So the hardware test compares count, pts, key, width, height — the fields both paths have.
 * Pixel equality is 2.4's (the same reason video has no checksum in the baseline).
 *
 * THREADS: the callbacks fire on the media framework's threads, not ours — and the NDK
 * serializes one instance's callbacks on one thread, which is what lets the stream-changed
 * callback write width/height/pix_fmt that the output callback then reads, unlocked.  One
 * producer thread (this file's) queues packets for the input callback, which fills the buffer it
 * was just handed and pushes it (the handoff runs producer -> callback — the measured direction,
 * see the note above the struct) and delivers outputs.  Locking: the queue's mutex (via dq_push)
 * and this backend's handoff mutex, never nested.  The FFmpeg side (the demuxer) is touched only
 * by the producer thread — the same rule decode.c states, with the producer thread standing in
 * for the decode thread.
 *
 * The fallback rule (the spec's 硬解不可用回退) lives in decode.c's dispatch: if the ladder below
 * fails at any step, or if the first-buffer probe finds the buffers are not app-addressable,
 * decode_stream() runs the software path instead and reports the event once.  This file reports
 * WHERE it failed; it does not decide the fallback.  Both run synchronously on the caller's
 * thread — every ladder call answers on the spot, and the probe feeds one packet and waits on the
 * callback's first answer with a 3 s timeout — so the fallback decision is made before a single
 * extra thread exists.  Measured 2026-10-23, this is not hypothetical: the emulator's AVC decoder
 * passes the whole ladder and then answers GetAddr NULL for every input buffer, so on this device
 * the hardware data path cannot run and the probe is what says so, honestly, at init time.
 */
#include "decode_hw.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>          /* the first-buffer probe's 3 s deadline (CLOCK_REALTIME — musl's
                              default condvar clock, so the deadline is comparable with the wait) */

#include <hilog/log.h>   /* the diagnosis lines — the first run's freeze was invisible without them */

/* Same domain/tag as cyplayer_napi.c — hilog/log.h defines both itself, so drop before set. */
#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

#include <libavformat/avformat.h>

#include <libavcodec/codec_id.h>   /* AV_CODEC_ID_H264 / _HEVC */
#include <libavcodec/codec_par.h>  /* AVCodecParameters, avcodec_parameters_from_context not needed */
#include <libavcodec/packet.h>

#include <libavutil/avutil.h>      /* AV_NOPTS_VALUE, av_rescale_q */
#include <libavutil/error.h>
#include <libavutil/mathematics.h>
#include <libavutil/rational.h>

#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avbuffer_info.h>
#include <multimedia/player_framework/native_averrors.h>

/* The packet handoff — and the DIRECTION is the measured lesson of the first run (2026-10-23):
 * the producer thread queues PACKETS and the framework's onNeedInputBuffer callback fills the
 * buffer it was just handed.  The first version inverted this (the callback handed buffers to the
 * producer, which memcpy'd later) and died in memcpy: OH_AVBuffer_GetAddr answered NULL for a
 * buffer used after its callback returned (SIGSEGV at that memcpy, rdi = 0, rdx = 3421 — a
 * packet's worth).  The header's NULL causes include "parameter structure verification" — the
 * wrapper is the framework's, and the documented samples fill inside the callback.  So: fill
 * inside the callback, queue the packets.  A small ring of malloc'd descriptors, guarded by its
 * own mutex — never nested with the queue's.  The same mutex carries the drain condvar (the
 * producer waits here after EOS; the output callback signals it when an output buffer arrives
 * flagged EOS, when onError fires, or when stop is set).  The per-packet malloc is fine here —
 * decode.h's no-allocation rule is for the frame-record path, and the software backend's FFmpeg
 * side allocates too. */
#define HANDOFF_CAP 32
struct pkt_desc {
  int64_t pts_us;                   /* already µs — the producer converted on the way in */
  int key;
  int eos;
  int size;
  uint8_t data[];
};
struct handoff {
  struct pkt_desc *slot[HANDOFF_CAP];
  int head, count;
  int closed;                       /* set at stop; waiters wake and leave */
  int eos_seen;                     /* an output buffer arrived flagged EOS — the run is done */
  /* The first-buffer probe (hw_backend_open): an input buffer's address can only be read
   * honestly inside the callback that was just handed it (the note above the struct), so the
   * first GetAddr answer is recorded here and handed to open through first_cv — open feeds the
   * stream's first packet through the normal path and checks the answer with a 3 s timeout.
   * Measured 2026-10-23: the emulator's AVC decoder answers NULL even inside the callback (buf
   * pointer valid, addr 0) — the data path cannot run here, and that is an init failure in the
   * spec's sense (step 5).  On a device that answers non-NULL, the fill landed and the run
   * continues. */
  int first_answered;
  uint8_t *first_addr;
  pthread_cond_t first_cv;
  pthread_mutex_t m;
  pthread_cond_t cv;                /* ring traffic */
  pthread_cond_t drain_cv;          /* the producer's post-EOS wait */
};

struct hw_decoder {
  struct decode_queue *q;           /* the shared queue + policy (decode_internal.h) */
  struct demux_source *src;
  int stream_index;
  OH_AVCodec *codec;
  int started;                      /* got past Start — only then is Stop valid */

  /* the format-derived fields every record carries (the stream-changed callback updates them;
   * same callback thread as the output callback — see the header's THREADS note) */
  int width, height;
  char pix_fmt[32];

  struct handoff ho;
  pthread_mutex_t stop_m;
  int stop;

  int failed;                       /* onError fired (the error code); 0 = none */
  pthread_t tid;
};

/* The pixel formats the emulator's decoder has been seen to output, mapped to the names the
 * software path would print.  The test does NOT compare pix_fmt (see the header), so this table
 * is for the log line, not for an assertion — an unmapped value prints its number. */
static const char *pixfmt_name(int64_t v) {
  switch (v) {
    case 0:  return "yuv420p";      /* OH_PM_YUV420P == AV_PIX_FMT_YUV420P == 0 */
    case 11: return "nv12";         /* OH_PM_NV12 — the value the NDK's enum gives NV12 */
    default: return NULL;
  }
}

/* The producer pushes one descriptor; blocks at capacity (the callback drains the ring).  Returns
 * 0 if the ring was closed — the caller keeps the descriptor and frees it. */
static int handoff_push(struct hw_decoder *d, struct pkt_desc *desc) {
  int ok = 0;

  pthread_mutex_lock(&d->ho.m);
  while (!d->ho.closed && d->ho.count == HANDOFF_CAP)
    pthread_cond_wait(&d->ho.cv, &d->ho.m);
  if (!d->ho.closed) {
    int tail = (d->ho.head + d->ho.count) % HANDOFF_CAP;
    d->ho.slot[tail] = desc;
    d->ho.count++;
    ok = 1;
    pthread_cond_signal(&d->ho.cv);   /* a callback may be waiting for a packet */
  }
  pthread_mutex_unlock(&d->ho.m);
  return ok;
}

/* The callback pops one descriptor; blocks until one arrives or the ring closes.  NULL = closed
 * with nothing queued (we are stopping).  A popped descriptor is the popper's to free. */
static struct pkt_desc *handoff_pop(struct hw_decoder *d) {
  struct pkt_desc *desc = NULL;

  pthread_mutex_lock(&d->ho.m);
  while (!d->ho.closed && d->ho.count == 0)
    pthread_cond_wait(&d->ho.cv, &d->ho.m);
  if (d->ho.count > 0) {
    desc = d->ho.slot[d->ho.head];
    d->ho.head = (d->ho.head + 1) % HANDOFF_CAP;
    d->ho.count--;
  }
  pthread_mutex_unlock(&d->ho.m);
  return desc;
}

static int stopped(struct hw_decoder *d) {
  int s;

  pthread_mutex_lock(&d->stop_m);
  s = d->stop;
  pthread_mutex_unlock(&d->stop_m);
  return s;
}

/* --- the framework's callbacks (its threads) --------------------------------------------- */

static void on_error(OH_AVCodec *codec, int32_t errorCode, void *userData) {
  struct hw_decoder *d = (struct hw_decoder *)userData;
  (void)codec;
  OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "hw cb onError: %{public}d", errorCode);
  d->failed = (int)errorCode;       /* AV_ERR_OK is 0; anything here is a real error */
  pthread_mutex_lock(&d->ho.m);
  pthread_cond_signal(&d->ho.drain_cv);   /* the producer may be waiting out the drain */
  pthread_mutex_unlock(&d->ho.m);
}

static void on_stream_changed(OH_AVCodec *codec, OH_AVFormat *format, void *userData) {
  struct hw_decoder *d = (struct hw_decoder *)userData;
  int64_t v;
  (void)codec;
  if (OH_AVFormat_GetLongValue(format, OH_MD_KEY_WIDTH, &v))
    d->width = (int)v;
  if (OH_AVFormat_GetLongValue(format, OH_MD_KEY_HEIGHT, &v))
    d->height = (int)v;
  if (OH_AVFormat_GetLongValue(format, OH_MD_KEY_PIXEL_FORMAT, &v)) {
    const char *n = pixfmt_name(v);
    if (n)
      snprintf(d->pix_fmt, sizeof d->pix_fmt, "%s", n);
    else
      snprintf(d->pix_fmt, sizeof d->pix_fmt, "num%lld", (long long)v);
  }
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "hw cb streamChanged: %{public}dx%{public}d %{public}s",
               d->width, d->height, d->pix_fmt);
}

static void on_need_input_buffer(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer,
                                 void *userData) {
  struct hw_decoder *d = (struct hw_decoder *)userData;
  struct pkt_desc *desc = handoff_pop(d);   /* blocks until a packet arrives or we close */
  uint8_t *addr;

  if (!desc)
    return;          /* closing — the framework reclaims the buffer on Stop/Destroy */

  /* Fill inside the callback — the buffer is the framework's, valid right now.  This is the
   * measured reason the handoff runs in this direction (the note above the struct). */
  addr = OH_AVBuffer_GetAddr(buffer);

  /* The first answer belongs to hw_backend_open's probe (the note above the struct) — this is
   * the only place the address can honestly be read, so it is the only place the probe can ask.
   * A non-NULL answer means the fill and push below are the normal path and the run continues;
   * a NULL answer means neither can happen — a buffer you cannot touch cannot be filled — and
   * the probe tears the run down. */
  pthread_mutex_lock(&d->ho.m);
  if (!d->ho.first_answered) {
    d->ho.first_answered = 1;
    d->ho.first_addr = addr;
    pthread_cond_signal(&d->ho.first_cv);
  }
  pthread_mutex_unlock(&d->ho.m);

  static int cb_seen = 0;
  if (cb_seen < 3) {
    cb_seen++;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hw cb needInput: idx=%{public}u buf=%{public}p addr=%{public}p size=%{public}d",
                 index, (void *)buffer, (void *)addr, desc->size);
  }
  if (!addr) {
    /* Cannot fill — so do not push garbage either (measured 2026-10-23: pushing an unfilled
     * buffer on the emulator wedged the codec service, and the callback thread carried the
     * client lock into the wedge — Stop could never get it back).  Return without pushing; the
     * framework reclaims the buffer on Stop/Destroy, the same way the closing path above does. */
    free(desc);
    return;
  }
  if (desc->size > 0)
    memcpy(addr, desc->data, (size_t)desc->size);
  OH_AVCodecBufferAttr attr;
  attr.pts = desc->pts_us;          /* already µs — converted on the producer side */
  attr.size = desc->size;
  attr.offset = 0;
  attr.flags = desc->eos ? (uint32_t)AVCODEC_BUFFER_FLAGS_EOS
                         : (desc->key ? (uint32_t)AVCODEC_BUFFER_FLAGS_SYNC_FRAME : 0);
  OH_AVBuffer_SetBufferAttr(buffer, &attr);
  OH_VideoDecoder_PushInputBuffer(codec, index);
  free(desc);
}

static void on_new_output_buffer(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer,
                                 void *userData) {
  struct hw_decoder *d = (struct hw_decoder *)userData;
  struct decode_frame rec;
  OH_AVCodecBufferAttr attr;

  (void)codec;
  if (OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK) {
    OH_VideoDecoder_FreeOutputBuffer(codec, index);
    return;
  }

  /* The EOS marker arrives as a zero-size output buffer — it is the framework's "drain done"
   * signal, not a frame, so it wakes the producer and is not queued as a record. */
  if (attr.flags & (uint32_t)AVCODEC_BUFFER_FLAGS_EOS) {
    pthread_mutex_lock(&d->ho.m);
    d->ho.eos_seen = 1;
    pthread_cond_signal(&d->ho.drain_cv);
    pthread_mutex_unlock(&d->ho.m);
    OH_VideoDecoder_FreeOutputBuffer(codec, index);
    return;
  }

  static int out_seen = 0;
  if (out_seen < 3) {
    out_seen++;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "hw cb newOutput: idx=%{public}u pts=%{public}lld flags=%{public}u",
                 index, (long long)attr.pts, attr.flags);
  }
  memset(&rec, 0, sizeof rec);
  rec.pts_us = (attr.pts == AV_NOPTS_VALUE) ? DECODE_NO_PTS : (long long)attr.pts;  /* already µs */
  rec.key = (attr.flags & (uint32_t)AVCODEC_BUFFER_FLAGS_SYNC_FRAME) ? 1 : 0;
  rec.width = d->width;
  rec.height = d->height;
  snprintf(rec.pix_fmt, sizeof rec.pix_fmt, "%s", d->pix_fmt);
  /* duration_us and pict_type stay empty — the attr has no duration and the NDK reports no
   * per-frame picture type.  The test knows this path cannot report them (the header). */

  dq_push(d->q, &rec);              /* may block at capacity — callbacks are threads, fine */
  OH_VideoDecoder_FreeOutputBuffer(codec, index);
}

/* --- the producer thread (ours) ----------------------------------------------------------- */

/* The init ladder — the same five calls hwprobe.c runs (same step numbering), now with the data
 * path hanging off them.  Returns -1 if the ladder passed, else the step index that failed.
 * Runs on the caller's thread (hw_backend_open) — every call answers synchronously. */
#define LADDER_CREATE       0
#define LADDER_SETCALLBACK  1
#define LADDER_CONFIGURE    2
#define LADDER_PREPARE      3
#define LADDER_START        4
#define LADDER_BUFFERS      5   /* not a ladder step — the first-buffer probe's answer: the
                                   buffers this device hands back are not app-addressable */

static int hw_ladder(struct hw_decoder *d, const AVStream *st) {
  OH_AVCodecAsyncCallback cb = { on_error, on_stream_changed, on_need_input_buffer,
                                 on_new_output_buffer };
  OH_AVFormat *fmt;
  const char *mime;

  /* The codec id decides the mime — the two D6 names and nothing else (decode.h). */
  mime = (st->codecpar->codec_id == AV_CODEC_ID_HEVC) ? OH_AVCODEC_MIMETYPE_VIDEO_HEVC
                                                      : OH_AVCODEC_MIMETYPE_VIDEO_AVC;
  d->codec = OH_VideoDecoder_CreateByMime(mime);
  if (!d->codec)
    return LADDER_CREATE;

  fmt = OH_AVFormat_Create();
  if (!fmt)
    return -2;                       /* ours, not the framework's: OOM — a hard error */
  /* The stream's real dimensions from the demuxer — the probe passed hints; here they are the
   * stream's own, which is what the backend configures with. */
  OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_WIDTH, st->codecpar->width);
  OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_HEIGHT, st->codecpar->height);

  if (OH_VideoDecoder_SetCallback(d->codec, cb, d) != AV_ERR_OK) { OH_AVFormat_Destroy(fmt); OH_VideoDecoder_Destroy(d->codec); return LADDER_SETCALLBACK; }
  if (OH_VideoDecoder_Configure(d->codec, fmt) != AV_ERR_OK)       { OH_AVFormat_Destroy(fmt); OH_VideoDecoder_Destroy(d->codec); return LADDER_CONFIGURE; }
  OH_AVFormat_Destroy(fmt);
  if (OH_VideoDecoder_Prepare(d->codec) != AV_ERR_OK)              { OH_VideoDecoder_Destroy(d->codec); return LADDER_PREPARE; }
  d->started = 1;
  if (OH_VideoDecoder_Start(d->codec) != AV_ERR_OK)                { d->started = 0; OH_VideoDecoder_Destroy(d->codec); return LADDER_START; }
  return -1;
}

static void *hw_thread(void *opaque) {
  struct hw_decoder *d = (struct hw_decoder *)opaque;
  AVPacket *pkt = av_packet_alloc();

  if (!pkt) {
    d->failed = -1;
    dq_eof(d->q);
    return NULL;
  }

  /* Read packets and queue them for the input callback (the handoff's direction — see the note
   * above the struct).  The pts is converted to µs here, the same conversion decode.c does, so
   * both paths report the same pts for the same frame. */
  while (!stopped(d)) {
    int ret = av_read_frame(d->src->fmt, pkt);
    if (ret < 0)
      break;                         /* AVERROR_EOF or a real read error — both end the feed */
    if (pkt->stream_index == d->stream_index) {
      struct pkt_desc *desc = malloc(offsetof(struct pkt_desc, data) + (size_t)pkt->size);
      if (!desc) {
        av_packet_unref(pkt);
        break;                       /* our OOM — end the feed */
      }
      desc->pts_us = (pkt->pts == AV_NOPTS_VALUE) ? AV_NOPTS_VALUE
                   : (long long)av_rescale_q(pkt->pts,
                                             d->src->fmt->streams[d->stream_index]->time_base,
                                             (AVRational){ 1, 1000000 });
      desc->key = !!(pkt->flags & AV_PKT_FLAG_KEY);
      desc->eos = 0;
      desc->size = pkt->size;
      memcpy(desc->data, pkt->data, (size_t)pkt->size);
      if (!handoff_push(d, desc)) {  /* closed — we are stopping */
        av_packet_unref(pkt);
        break;
      }
    }
    av_packet_unref(pkt);
  }

  /* EOS: one empty descriptor, through the handoff like any other. */
  if (!stopped(d)) {
    struct pkt_desc *desc = calloc(1, offsetof(struct pkt_desc, data));
    if (desc) {
      desc->eos = 1;
      if (!handoff_push(d, desc))
        free(desc);
    }
  }

  /* Wait for the drain: the output callback pushes records as they arrive and signals when the
   * framework hands us an EOS-flagged output (or when onError fired, or when stop was set).
   * The consumer keeps draining the queue from decode_stream's side — the batch rule — so the
   * callback's dq_push can block at capacity without deadlocking: capacity frees from the
   * consumer side, the drain wakes from the callback side, and no lock is ever held twice. */
  pthread_mutex_lock(&d->ho.m);
  while (!d->ho.eos_seen && !d->failed && !d->stop)
    pthread_cond_wait(&d->ho.drain_cv, &d->ho.m);
  pthread_mutex_unlock(&d->ho.m);

  if (d->started)
    OH_VideoDecoder_Stop(d->codec);
  if (d->codec)
    OH_VideoDecoder_Destroy(d->codec);
  av_packet_free(&pkt);

  pthread_mutex_lock(&d->ho.m);
  d->ho.closed = 1;
  pthread_cond_broadcast(&d->ho.cv);
  pthread_cond_broadcast(&d->ho.drain_cv);
  pthread_mutex_unlock(&d->ho.m);

  dq_eof(d->q);
  return NULL;
}

/* --- the entry points decode.c's dispatch uses (see decode_hw.h) -------------------------- */

/* The first-buffer probe.  The ladder proved the codec ANSWERS; this proves the data path can
 * carry data.  Feed the stream's first packet through the normal handoff and let the callback's
 * first GetAddr answer decide — the callback records it (the only place the address can honestly
 * be read, see the note above the struct).  3 s is generous: measured 2026-10-23, the emulator's
 * callbacks fire within the millisecond Start returns.  A NULL answer — or no answer — is an init
 * failure in the spec's sense: report the step, decode_stream falls back to software and reports
 * the event.  Runs on the caller's thread before the producer exists, so the demuxer is still
 * single-owner and the first packet read here is the producer's to skip, not to share. */
static int hw_probe_first_buffer(struct hw_decoder *d, struct demux_source *src, int stream_index) {
  const AVStream *st = src->fmt->streams[stream_index];
  AVPacket *pkt = av_packet_alloc();
  struct pkt_desc *desc;
  struct timespec deadline;
  int ok = 0;

  if (!pkt)
    return -2;                       /* ours: OOM — a hard error, not a fallback trigger */
  for (;;) {
    int ret = av_read_frame(src->fmt, pkt);
    if (ret < 0)
      break;                         /* EOF before our stream's first packet — nothing to feed */
    if (pkt->stream_index == stream_index)
      break;
    av_packet_unref(pkt);
  }
  if (pkt->size <= 0) {
    av_packet_free(&pkt);
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "hw open probe: no packet to feed -> fallback");
    return LADDER_BUFFERS;
  }

  desc = malloc(offsetof(struct pkt_desc, data) + (size_t)pkt->size);
  if (!desc) {
    av_packet_free(&pkt);
    return -2;
  }
  desc->pts_us = (pkt->pts == AV_NOPTS_VALUE) ? AV_NOPTS_VALUE
               : (long long)av_rescale_q(pkt->pts, st->time_base, (AVRational){ 1, 1000000 });
  desc->key = !!(pkt->flags & AV_PKT_FLAG_KEY);
  desc->eos = 0;
  desc->size = pkt->size;
  memcpy(desc->data, pkt->data, (size_t)pkt->size);
  av_packet_free(&pkt);

  handoff_push(d, desc);             /* the callback pops it, fills, pushes — and answers */

  pthread_mutex_lock(&d->ho.m);
  clock_gettime(CLOCK_REALTIME, &deadline);
  deadline.tv_sec += 3;
  while (!d->ho.first_answered) {
    if (pthread_cond_timedwait(&d->ho.first_cv, &d->ho.m, &deadline) == ETIMEDOUT)
      break;
  }
  ok = d->ho.first_answered && d->ho.first_addr != NULL;
  if (!ok && d->ho.count > 0) {      /* timeout path — the desc is still the ring's; free it */
    free(d->ho.slot[d->ho.head]);
    d->ho.head = (d->ho.head + 1) % HANDOFF_CAP;
    d->ho.count--;
  }
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "hw open probe: answered=%{public}d addr=%{public}p -> %{public}s",
               d->ho.first_answered, (void *)d->ho.first_addr, ok ? "continue" : "fallback");
  pthread_mutex_unlock(&d->ho.m);

  if (!ok) {                         /* the codec is up (the ladder passed) — tear it down */
    /* Close the ring BEFORE Stop: a callback blocked in handoff_pop would hold Stop hostage
     * (Stop waits for its callbacks to finish), and the first run proved the framework does
     * request more buffers while the probe is deciding.  Woken callbacks return without pushing
     * (the buffer is reclaimed on Stop/Destroy), and Stop gets its client lock back. */
    pthread_mutex_lock(&d->ho.m);
    d->ho.closed = 1;
    pthread_cond_broadcast(&d->ho.cv);
    pthread_mutex_unlock(&d->ho.m);
    OH_VideoDecoder_Stop(d->codec);
    OH_VideoDecoder_Destroy(d->codec);
    d->started = 0;
    return LADDER_BUFFERS;
  }
  return -1;                         /* the fill landed — the data path is real on this device */
}

int hw_backend_open(struct hw_decoder **out, struct decode_queue *q, struct demux_source *src,
                    int stream_index) {
  struct hw_decoder *d = calloc(1, sizeof *d);
  int step;

  *out = NULL;
  if (!d)
    return -2;                       /* ours: OOM — a hard error, not a fallback trigger */
  d->q = q;
  d->src = src;
  d->stream_index = stream_index;
  pthread_mutex_init(&d->ho.m, NULL);
  pthread_cond_init(&d->ho.cv, NULL);
  pthread_cond_init(&d->ho.drain_cv, NULL);
  pthread_cond_init(&d->ho.first_cv, NULL);
  pthread_mutex_init(&d->stop_m, NULL);

  step = hw_ladder(d, src->fmt->streams[stream_index]);
  if (step == -1)
    step = hw_probe_first_buffer(d, src, stream_index);   /* the data path's first question */
  if (step == -1) {
    *out = d;                        /* ladder passed AND the probe answered — ready to start */
    return -1;
  }
  /* Something failed; the ladder destroyed the codec on every post-create failure path (and the
   * probe destroyed it too), and the create failure left no codec at all.  Free the bookkeeping
   * and report the step. */
  pthread_mutex_destroy(&d->ho.m);
  pthread_cond_destroy(&d->ho.cv);
  pthread_cond_destroy(&d->ho.drain_cv);
  pthread_cond_destroy(&d->ho.first_cv);
  pthread_mutex_destroy(&d->stop_m);
  free(d);
  return step;
}

int hw_backend_start(struct hw_decoder *d) {
  if (pthread_create(&d->tid, NULL, hw_thread, d) != 0) {
    /* The codec is up but no thread will feed it — tear the codec down here, signal the queue's
     * consumer, free the backend (decode_hw.h's promise), and report.  (The ladder passed, so the
     * codec exists and is started.) */
    OH_VideoDecoder_Stop(d->codec);
    OH_VideoDecoder_Destroy(d->codec);
    dq_eof(d->q);
    pthread_mutex_destroy(&d->ho.m);
    pthread_cond_destroy(&d->ho.cv);
    pthread_cond_destroy(&d->ho.drain_cv);
    pthread_cond_destroy(&d->ho.first_cv);
    pthread_mutex_destroy(&d->stop_m);
    free(d);
    return -1;
  }
  return 0;
}

void hw_backend_stop(struct hw_decoder *d) {
  pthread_mutex_lock(&d->stop_m);
  d->stop = 1;
  pthread_mutex_unlock(&d->stop_m);
  pthread_mutex_lock(&d->ho.m);
  d->ho.closed = 1;
  pthread_cond_broadcast(&d->ho.cv);      /* wake a producer blocked at capacity */
  pthread_cond_broadcast(&d->ho.drain_cv);   /* wake a producer waiting out the drain */
  pthread_mutex_unlock(&d->ho.m);
}

void hw_backend_join(struct hw_decoder *d) {
  pthread_join(d->tid, NULL);             /* the producer signals dq_eof on the way out */
  pthread_mutex_lock(&d->ho.m);           /* descriptors the callbacks never got to */
  while (d->ho.count > 0) {
    free(d->ho.slot[d->ho.head]);
    d->ho.head = (d->ho.head + 1) % HANDOFF_CAP;
    d->ho.count--;
  }
  pthread_mutex_unlock(&d->ho.m);
  pthread_mutex_destroy(&d->ho.m);
  pthread_cond_destroy(&d->ho.cv);
  pthread_cond_destroy(&d->ho.drain_cv);
  pthread_cond_destroy(&d->ho.first_cv);
  pthread_mutex_destroy(&d->stop_m);
  free(d);
}
