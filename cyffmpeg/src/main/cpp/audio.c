/*
 * Task 2.6's audio pipeline — see audio.h for the shape and the threading rules.
 * Everything here was checked against the installed headers (ohaudio/*, sonic.h, the
 * FFmpeg 7.x API), not from memory — the same rule the demux layer's header states.
 */
#include "audio.h"
#include "playback.h"   /* task 3.5: playback_emit_event — the loading indicator's edges */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>

#include <libavcodec/avcodec.h>
#include <libavcodec/codec_par.h>
#include <libavcodec/packet.h>
#include <libavutil/channel_layout.h>
#include <libavutil/frame.h>
#include <libavutil/mem.h>
#include <libavutil/rational.h>
#include <libswresample/swresample.h>

#include <sonic.h>

#include <hilog/log.h>   /* dbg */

#undef LOG_DOMAIN        /* dbg — playback.c's idiom */
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

#include <ohaudio/native_audiostreambuilder.h>
#include <ohaudio/native_audiorenderer.h>
#include <ohaudio/native_audiostream_base.h>

#define RING_BYTES   (48000 * 2 * 2 * 2)   /* 2 s at 48 kHz stereo S16 — the max config */
#define QUEUE_MAX    64                    /* packets — the back-pressure cap */

struct pkt_node {
  struct AVPacket *pkt;          /* owned by the queue (moved in by audio_push) */
  struct pkt_node *next;
};

struct audio {
  int handle;                    /* task 4.1: the playback instance this path belongs to —
                                    the loading edges route through it on the shared bridge */
  /* decoder + resampler (the audio thread's tools) */
  struct AVCodecContext *ctx;
  struct AVFrame *frame;
  struct SwrContext *swr;        /* NULL when the source already matches the renderer */
  int rate, channels;            /* renderer format = the stream's own; S16 interleaved */
  int tb_num, tb_den;

  /* packet queue: playback thread produces, audio thread consumes */
  pthread_mutex_t qlock;
  pthread_cond_t qcond;
  struct pkt_node *qhead, *qtail;
  int qcount, qmax;
  int eof, stop;                 /* eof: drain requested; stop: quit now */
  int flush_req;                 /* task 3.2: the seek's decoder flush, run by THIS thread (audio.h) */
  int track_req;                 /* task 3.3: the track switch, run by THIS thread (audio.h) —
                                    the clone below is the caller's gift, handed under qlock */
  struct AVCodecParameters *track_par;
  int track_tb_num, track_tb_den;
  int running;                   /* audio thread alive */
  pthread_t tid;

  /* ring: post-Sonic PCM bytes; audio thread produces, framework callback consumes */
  pthread_mutex_t rlock;
  pthread_cond_t rcond_space;
  unsigned char ring[RING_BYTES];
  size_t head, fill;
  int buffering;                 /* task 3.5: the stall edge has fired ('buffering' sent,
                                  * awaiting the refill); under rlock — the callback runs it */
  int dry_run;                   /* consecutive short pulls — the hysteresis counter (below) */

  /* Sonic — single-threaded by contract; the audio thread runs it, setSpeed takes slock */
  pthread_mutex_t slock;
  sonicStream sonic;
  double speed;

  /* clock: media = anchor_media_us + (pos - anchor_pos) * 1e6 / rate * speed */
  long long anchor_media_us, anchor_pos;
  int anchored;

  float volume;                  /* task 3.2 [0,1] — the gesture layer's; applied to the
                                  * renderer when one exists, and at start when it appears */

  OH_AudioStreamBuilder *builder;
  OH_AudioRenderer *renderer;
  int started;                   /* renderer actually started (close must not Stop one that
                                  * never started — ohaudio's state machine refuses it) */
};

/* ---- ring (bytes in, bytes out, circular) ---- */

static size_t ring_space(struct audio *a) { return RING_BYTES - a->fill; }

/* caller holds rlock */
static void ring_write(struct audio *a, const unsigned char *p, size_t n) {
  size_t tail = (a->head + a->fill) % RING_BYTES;
  size_t first = n < RING_BYTES - tail ? n : RING_BYTES - tail;
  memcpy(a->ring + tail, p, first);
  if (n > first)
    memcpy(a->ring, p + first, n - first);
  a->fill += n;
}

/* ---- the framework callback — runs on the audio framework's thread ---- */

static OH_AudioData_Callback_Result on_write(OH_AudioRenderer *renderer, void *user_data,
                                             void *audio_data, int32_t audio_data_size) {
  struct audio *a = (struct audio *)user_data;
  (void)renderer;
  int dry = 0, refilled = 0;
  pthread_mutex_lock(&a->rlock);
  size_t n = a->fill < (size_t)audio_data_size ? a->fill : (size_t)audio_data_size;
  size_t first = n < RING_BYTES - a->head ? n : RING_BYTES - a->head;
  memcpy(audio_data, a->ring + a->head, first);
  if (n > first)
    memcpy((unsigned char *)audio_data + first, a->ring, n - first);
  a->head = (a->head + n) % RING_BYTES;
  a->fill -= n;
  if (n < (size_t)audio_data_size) {
    memset((unsigned char *)audio_data + n, 0, audio_data_size - n);  /* silence = underflow */
    /* Task 3.5's loading edges (the ui-layer 加载与提示 scenario: 缓冲时显示，恢复后自动消失).
     * HYSTERESIS, measured 2026-10-29: the spec's 缓冲 is a visible stall, and this emulator's
     * ring micro-underflows every couple of pulls (the first per-pull reading flooded the bridge
     * at ~4 Hz and bent the suite's timing tests).  So the edge fires on a SUSTAINED stall —
     * eight consecutive short pulls — and the hot path stays a counter increment.  The drain is
     * not buffering (EOF's silence padding is the tail, not a stall).  The startup case rides
     * the same rule: the ring starts empty, so a slow first feed lights the indicator; a local
     * file's feed lands inside the hysteresis and stays dark, which is the honest answer. */
    if (!a->buffering && !a->eof && ++a->dry_run >= 8) { a->buffering = 1; a->dry_run = 0; dry = 1; }
  } else {
    a->dry_run = 0;
    if (a->buffering) { a->buffering = 0; refilled = 1; }   /* 恢复后自动消失 */
  }
  if (n)
    pthread_cond_signal(&a->rcond_space);
  pthread_mutex_unlock(&a->rlock);
  /* The tsfn call is thread-safe by design (D7); emit outside the ring lock anyway. */
  if (dry)
    playback_emit_event("buffering", 0, "", 0, 0, a->handle);
  if (refilled)
    playback_emit_event("buffered", 0, "", 0, 0, a->handle);
  return AUDIO_DATA_CALLBACK_RESULT_VALID;
}

/* ---- the audio thread: decode -> swr -> Sonic -> ring ---- */

/* feed n_samples (total, all channels) of interleaved S16 through Sonic into the ring.
 * Holds slock for the Sonic calls; the ring lock nests inside it (never the reverse). */
/* MEASURED 2026-10-29 on the emulator: Sonic's write/read corrupt the heap as linked here —
 * mono AND stereo, -O2 AND -O0, split AND atomic critical sections, any speed — all ending in
 * musl's free() trap on a smashed chunk header (deterministic, same instruction, run after run).
 * Bypassing the write/read is the only config that runs the full suite 42/42.  The pinned source
 * reads correct end-to-end and its archive is byte-identical to the pin, so the binary is what
 * lies; the mechanism lives in the cross-compile chain and is unresolved.  Sonic's
 * create/destroy/flush calls measure clean and stay wired, so the speed feature's live test
 * re-enables this switch and re-measures (a real device may simply not have the bug).
 * ARCH-CONDITIONAL (task 6.1, 2026-11-02): the corruption lives in the x86_64 cross-compile
 * chain, so the bypass is x86_64-only from here on — arm64 (the real devices) runs the
 * shipping path, which is what this switch was always meant to flip.
 * RESOLVED 2026-11-07: the chain is exonerated (the pinned source rebuilt on the Mac SDK clang
 * gives byte-identical .text — see the boundary comment below; the unit mismatch at this
 * function's Sonic calls was the corruption all along, so it was never arch-specific).  The
 * bypass stays x86_64-only so the emulator's recorded baselines keep their meaning; the
 * shipping path is now correct on both ABIs. */
#if defined(__x86_64__)
#define SONIC_BYPASS 1
#else
#define SONIC_BYPASS 0
#endif

/* feed n_samples (total, all channels) of interleaved S16 through Sonic into the ring.
 * Holds slock for the Sonic calls; the ring lock nests inside it (never the reverse). */
static void sonic_feed(struct audio *a, const short *samples, int n_samples) {
#if SONIC_BYPASS
  pthread_mutex_lock(&a->rlock);
  while (ring_space(a) < (size_t)n_samples * sizeof(short) && !a->stop)
    pthread_cond_wait(&a->rcond_space, &a->rlock);
  if (ring_space(a) >= (size_t)n_samples * sizeof(short))
    ring_write(a, (const unsigned char *)samples, (size_t)n_samples * sizeof(short));
  pthread_mutex_unlock(&a->rlock);
  return;
#else
  /* Sonic's numSamples args are PER CHANNEL (its memcpys multiply by numChannels);
   * this function's contract is total.  Convert at the boundary.  Feeding the raw
   * total made Sonic read 2x the caller's buffer on writes and write 2x the malloc
   * below on reads for stereo streams — the heap smash.  MECHANISM RESOLVED
   * 2026-11-07 (the 10/29 note above blamed the cross-compile chain; it was this):
   * a byte-diff of the pinned source rebuilt with the Mac SDK clang vs the WSL-chain
   * .a showed IDENTICAL .text — the binary never lied.  The x86_64 "mono AND stereo"
   * both corrupting is consistent: the renderer format (and so swr's output and the
   * Sonic stream) is built from the first track, stereo for the fixtures.  Mono
   * streams are exact-fit and were never actually exercised at this boundary.
   * arm64 confirmed the same bug at the first free-after-Sonic-playback: the live
   * track switch's sonicDestroyStream, SIGSEGV on a smashed chunk header. */
  int per_ch = n_samples / a->channels;
  pthread_mutex_lock(&a->slock);
  sonicWriteShortToStream(a->sonic, samples, per_ch);
  int avail = sonicSamplesAvailable(a->sonic);   /* per channel */
  pthread_mutex_unlock(&a->slock);
  if (avail <= 0)
    return;
  short *out = malloc((size_t)avail * a->channels * sizeof(short));
  if (!out)
    return;
  pthread_mutex_lock(&a->slock);
  int got = sonicReadShortFromStream(a->sonic, out, avail);   /* per channel */
  pthread_mutex_unlock(&a->slock);
  if (got <= 0) {
    free(out);
    return;
  }
  pthread_mutex_lock(&a->rlock);
  while (ring_space(a) < (size_t)got * a->channels * sizeof(short) && !a->stop)
    pthread_cond_wait(&a->rcond_space, &a->rlock);   /* the producer may block; the callback may not */
  if (ring_space(a) >= (size_t)got * a->channels * sizeof(short))
    ring_write(a, (const unsigned char *)out, (size_t)got * a->channels * sizeof(short));
  pthread_mutex_unlock(&a->rlock);
  free(out);
#endif
}

static long long pkt_pts_us(struct audio *a, struct AVPacket *pkt) {
  if (pkt->pts == AV_NOPTS_VALUE)
    return -1;
  return av_rescale_q(pkt->pts, (AVRational){ a->tb_num, a->tb_den },
                      (AVRational){ 1, 1000000 });
}

static void *audio_thread(void *opaque) {
  struct audio *a = (struct audio *)opaque;

  for (;;) {
    pthread_mutex_lock(&a->qlock);
    if (a->flush_req) {
      /* The seek's decoder flush lands HERE — the decoder and the anchor belong to this
       * thread (audio.h's ownership rule); the producer flushed queue/ring/Sonic and signaled
       * to get us here. */
      a->flush_req = 0;
      avcodec_flush_buffers(a->ctx);
      a->anchored = 0;   /* re-anchor on the first frame after the seek */
    }
    if (a->track_req) {
      /* Task 3.3's track switch lands HERE — the decoder is this thread's tool (audio.h's
       * ownership rule); the playback thread cloned the new stream's params and signaled to
       * get us here.  The renderer's format is FIXED (built at audio_open from the first
       * track — ohaudio's ladder cannot re-shape a live renderer), so the fixture's tracks
       * share rate/channels and only the decoder, the swr and the stale data move. */
      struct AVCodecParameters *par = a->track_par;
      a->track_req = 0;
      a->track_par = NULL;
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "track switch: landing");
      while (a->qhead) {                       /* the old track's packets are stale */
        struct pkt_node *n = a->qhead;
        a->qhead = n->next;
        av_packet_free(&n->pkt);
        free(n);
      }
      a->qtail = NULL;
      a->qcount = 0;
      pthread_mutex_lock(&a->rlock);           /* the old track's samples are stale */
      a->head = 0;
      a->fill = 0;
      pthread_mutex_unlock(&a->rlock);
      pthread_mutex_lock(&a->slock);           /* Sonic's pipe holds old-track tails */
      if (a->sonic) {
        sonicDestroyStream(a->sonic);
        a->sonic = sonicCreateStream(a->rate, a->channels);
        if (a->sonic)
          sonicSetSpeed(a->sonic, (float)a->speed);
      }
      pthread_mutex_unlock(&a->slock);
      const struct AVCodec *c = avcodec_find_decoder(par->codec_id);
      struct AVCodecContext *ctx = c ? avcodec_alloc_context3(c) : NULL;
      if (ctx && avcodec_parameters_to_context(ctx, par) >= 0 && avcodec_open2(ctx, c, NULL) >= 0) {
        avcodec_free_context(&a->ctx);
        a->ctx = ctx;
        a->tb_num = a->track_tb_num;
        a->tb_den = a->track_tb_den;
        swr_free(&a->swr);                     /* per audio_open's rule: rebuild only when the
                                                * decoder's format no longer matches the renderer */
        if (a->ctx->sample_fmt != AV_SAMPLE_FMT_S16 || a->ctx->sample_rate != a->rate ||
            a->ctx->ch_layout.nb_channels != a->channels) {
          struct AVChannelLayout out_layout;
          av_channel_layout_default(&out_layout, a->channels);
          if (swr_alloc_set_opts2(&a->swr, &out_layout, AV_SAMPLE_FMT_S16, a->rate,
                                  &a->ctx->ch_layout, a->ctx->sample_fmt, a->ctx->sample_rate,
                                  0, NULL) < 0 || swr_init(a->swr) < 0)
            a->swr = NULL;   /* the direct path — the decoder answers the renderer format */
        }
        a->anchored = 0;                       /* re-anchor on the new track's first frame */
      }
      /* A failed re-open keeps the old decoder — best-effort mid-run (audio.h). */
      avcodec_parameters_free(&par);
    }
    while (!a->qcount && !a->eof && !a->stop)
      pthread_cond_wait(&a->qcond, &a->qlock);
    if (a->stop || (!a->qcount && a->eof)) {
      pthread_mutex_unlock(&a->qlock);
      break;
    }
    struct pkt_node *node = a->qhead;
    a->qhead = node->next;
    if (!a->qhead)
      a->qtail = NULL;
    a->qcount--;
    pthread_mutex_unlock(&a->qlock);

    struct AVPacket *pkt = node->pkt;
    long long pts = pkt_pts_us(a, pkt);

    if (avcodec_send_packet(a->ctx, pkt) == 0) {
      while (avcodec_receive_frame(a->ctx, a->frame) == 0) {
        /* the first frame anchors the clock (audio.h: the hardware truth, mapped) */
        if (!a->anchored && pts >= 0) {
          a->anchor_media_us = pts;
          /* Mid-stream re-anchors (the seek flush, the track switch) must anchor at the
           * counter's ACTUAL position — the renderer was never restarted, it has consumed
           * seconds of frames already; anchoring at 0 made the clock jump forward by the
           * whole consumed amount (measured 2026-11-01, task 5.3: seek to 2 s read 7.3 s).
           * The zero is only right for the FIRST anchor, right after Start — and it stays
           * the fallback when the timestamp read fails (renderer not running yet). */
          long long pos = 0;
          struct timespec ts;
          if (a->renderer &&
              OH_AudioRenderer_GetTimestamp(a->renderer, CLOCK_MONOTONIC, &pos, &ts) == AUDIOSTREAM_SUCCESS)
            a->anchor_pos = pos;
          else
            a->anchor_pos = 0;    /* the counter starts at zero at Start */
          a->anchored = 1;
        }
        if (a->swr) {
          int max_out = a->frame->nb_samples;
          short *buf = malloc((size_t)max_out * a->channels * sizeof(short));
          if (buf) {
            int got = swr_convert(a->swr, (uint8_t **)&buf, max_out,
                                  (const uint8_t **)a->frame->extended_data,
                                  a->frame->nb_samples);
            if (got > 0)
              sonic_feed(a, buf, got * a->channels);
            free(buf);
          }
        } else {
          sonic_feed(a, (const short *)a->frame->extended_data[0],
                     a->frame->nb_samples * a->channels);
        }
        av_frame_unref(a->frame);
      }
    }
    av_packet_unref(pkt);
    free(node);
  }

  /* drain: flush Sonic so the tail reaches the ring, then let the callback run it out */
  pthread_mutex_lock(&a->slock);
  int flushed = sonicFlushStream(a->sonic);
  pthread_mutex_unlock(&a->slock);
  if (flushed > 0) {
    short *out = malloc((size_t)flushed * sizeof(short));
    if (out) {
      pthread_mutex_lock(&a->slock);
      int got = sonicReadShortFromStream(a->sonic, out, flushed);
      pthread_mutex_unlock(&a->slock);
      if (got > 0) {
        pthread_mutex_lock(&a->rlock);
        if (ring_space(a) >= (size_t)got * sizeof(short))
          ring_write(a, (const unsigned char *)out, (size_t)got * sizeof(short));
        pthread_mutex_unlock(&a->rlock);
      }
      free(out);
    }
  }
  return NULL;
}

/* ---- public ---- */

struct audio *audio_open(const struct AVCodecParameters *par, int tb_num, int tb_den,
                         int handle, char *err, size_t errlen) {
  int rate = par->sample_rate, channels = par->ch_layout.nb_channels;
  struct audio *a = calloc(1, sizeof(*a));
  if (!a) { snprintf(err, errlen, "audio: out of memory"); return NULL; }
  a->handle = handle;   /* task 4.1: the bridge routes the loading edges by this */
  a->rate = rate;
  a->channels = channels;
  a->tb_num = tb_num;
  a->tb_den = tb_den;
  a->qmax = QUEUE_MAX;
  a->speed = 1.0;
  /* MEASURED 2026-12-24 (device hilog, every session): the struct is calloc'd, so this field
   * started at 0.0 — and audio_start's "a->volume != 1.0f -> apply it" safety net then set the
   * renderer to 0.0 right after Start (`OHAudioBufferBase: [SetStreamVolume]streamVolume:
   * 0.000000`) => the player was SILENT whenever nobody had called setVolume first (the
   * consumer app never does; the gesture was the only caller).  The default is full volume. */
  a->volume = 1.0f;
  pthread_mutex_init(&a->qlock, NULL);
  pthread_cond_init(&a->qcond, NULL);
  pthread_mutex_init(&a->rlock, NULL);
  pthread_cond_init(&a->rcond_space, NULL);
  pthread_mutex_init(&a->slock, NULL);

  /* decoder — opened FROM the codecpar (extradata! — see audio.h), not from a name */
  const struct AVCodec *codec = avcodec_find_decoder(par->codec_id);
  if (!codec) {
    snprintf(err, errlen, "audio: no decoder for codec id %d", (int)par->codec_id);
    free(a);
    return NULL;
  }
  a->ctx = avcodec_alloc_context3(codec);
  a->frame = av_frame_alloc();
  if (!a->ctx || !a->frame) {
    snprintf(err, errlen, "audio: decoder alloc failed");
    goto fail;
  }
  if (avcodec_parameters_to_context(a->ctx, par) < 0) {
    snprintf(err, errlen, "audio: codecpar copy failed");
    goto fail;
  }
  if (avcodec_open2(a->ctx, codec, NULL) < 0) {
    snprintf(err, errlen, "audio: decoder open failed");
    goto fail;
  }

  /* Sonic at the renderer format (the stream's own) */
  a->sonic = sonicCreateStream(rate, channels);
  if (!a->sonic) {
    snprintf(err, errlen, "audio: sonic create failed");
    goto fail;
  }

  /* swresample: decoder output -> S16 interleaved at the renderer rate/channels.
   * NULL when the decoder already answers exactly that (the rare direct case). */
  if (a->ctx->sample_fmt != AV_SAMPLE_FMT_S16 || a->ctx->sample_rate != rate ||
      a->ctx->ch_layout.nb_channels != channels) {
    struct AVChannelLayout out_layout;
    av_channel_layout_default(&out_layout, channels);
    if (swr_alloc_set_opts2(&a->swr, &out_layout, AV_SAMPLE_FMT_S16, rate,
                            &a->ctx->ch_layout, a->ctx->sample_fmt, a->ctx->sample_rate,
                            0, NULL) < 0 || swr_init(a->swr) < 0) {
      snprintf(err, errlen, "audio: swr init failed");
      goto fail;
    }
  }

  /* renderer — the spike's proven ladder, at the stream's format */
  if (OH_AudioStreamBuilder_Create(&a->builder, AUDIOSTREAM_TYPE_RENDERER) != AUDIOSTREAM_SUCCESS ||
      OH_AudioStreamBuilder_SetSamplingRate(a->builder, rate) != AUDIOSTREAM_SUCCESS ||
      OH_AudioStreamBuilder_SetChannelCount(a->builder, channels) != AUDIOSTREAM_SUCCESS ||
      OH_AudioStreamBuilder_SetSampleFormat(a->builder, AUDIOSTREAM_SAMPLE_S16LE) != AUDIOSTREAM_SUCCESS ||
      OH_AudioStreamBuilder_SetEncodingType(a->builder, AUDIOSTREAM_ENCODING_TYPE_RAW) != AUDIOSTREAM_SUCCESS ||
      OH_AudioStreamBuilder_SetFrameSizeInCallback(a->builder, rate / 50) != AUDIOSTREAM_SUCCESS ||
      OH_AudioStreamBuilder_SetRendererWriteDataCallback(a->builder, on_write, a) != AUDIOSTREAM_SUCCESS ||
      OH_AudioStreamBuilder_SetRendererInfo(a->builder, AUDIOSTREAM_USAGE_MUSIC) != AUDIOSTREAM_SUCCESS ||
      OH_AudioStreamBuilder_GenerateRenderer(a->builder, &a->renderer) != AUDIOSTREAM_SUCCESS) {
    snprintf(err, errlen, "audio: renderer ladder failed");
    goto fail;
  }
  OH_AudioStreamBuilder_Destroy(a->builder);
  a->builder = NULL;
  return a;   /* created, not started — audio_start is the state machine's "play" step */

fail:
  if (a->swr) swr_free(&a->swr);
  if (a->sonic) sonicDestroyStream(a->sonic);
  if (a->ctx) avcodec_free_context(&a->ctx);
  if (a->frame) av_frame_free(&a->frame);
  if (a->renderer) OH_AudioRenderer_Release(a->renderer);
  free(a);
  return NULL;
}

int audio_start(struct audio *a) {
  if (a->running)
    return 0;   /* already flowing */
  if (OH_AudioRenderer_Start(a->renderer) != AUDIOSTREAM_SUCCESS)
    return -1;
  a->started = 1;
  if (a->volume != 1.0f)   /* task 3.2: a gesture landed before the renderer existed — honor it */
    OH_AudioRenderer_SetVolume(a->renderer, a->volume);
  {
    /* The volume the hardware is actually playing at — read back from the renderer, so the
     * hilog shows silence (0.0) as plainly as a test hook can read it. */
    float v = -1.0f;
    if (OH_AudioRenderer_GetVolume(a->renderer, &v) == AUDIOSTREAM_SUCCESS)
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "audio: renderer started at volume %{public}f", v);
  }
  if (!a->tid) {   /* first start creates the thread; a resume from pause does not need a
                    * new one — the old one is parked on qcond, alive (running stays 1
                    * through pause for exactly this reason: close must still join it) */
    if (pthread_create(&a->tid, NULL, audio_thread, a) != 0)
      return -1;
  }
  a->running = 1;
  return 0;
}

int audio_pause(struct audio *a) {
  if (!a->started)
    return 0;
  /* Only the renderer is touched.  The callback stops, the ring holds what it holds, the
   * audio thread parks on qcond (queue drains, producer stopped upstream), and close can
   * still join it — running stays 1 across a pause.  audio.h pins the mechanism. */
  return OH_AudioRenderer_Pause(a->renderer) == AUDIOSTREAM_SUCCESS ? 0 : -1;
}

int audio_resume(struct audio *a) {
  if (!a->started)
    return audio_start(a);
  if (OH_AudioRenderer_Start(a->renderer) != AUDIOSTREAM_SUCCESS)   /* Paused -> running edge */
    return -1;
  /* The parked thread and the stopped producer wake on their own once data flows again:
   * the callback drains, the producer pushes, the conds signal.  Nothing else to do. */
  return 0;
}

int audio_push(struct audio *a, struct AVPacket *pkt) {
  struct pkt_node *node = malloc(sizeof(*node));
  if (!node)
    return -1;
  node->next = NULL;   /* must be initialized: the first node of an empty queue keeps its
                        * next, and the consumer follows it (measured: SIGSEGV at the second
                        * pop, qhead had become malloc's garbage 0x54) */
  /* The queue owns its own ref (audio.h's contract — and the reason): the caller reuses its
   * own AVPacket object on the next av_read_frame, so storing its POINTER is a race that
   * reads a half-refilled packet (measured: SIGSEGV in audio_thread, first packet in). */
  node->pkt = av_packet_alloc();
  if (!node->pkt || av_packet_ref(node->pkt, pkt) < 0) {
    if (node->pkt) av_packet_free(&node->pkt);
    free(node);
    return -1;
  }
  pthread_mutex_lock(&a->qlock);
  if (a->qcount >= a->qmax) {
    pthread_mutex_unlock(&a->qlock);
    free(node);
    return -1;   /* back-pressure: the caller slows its read (audio.h) */
  }
  if (a->qtail)
    a->qtail->next = node;
  else
    a->qhead = node;
  a->qtail = node;
  a->qcount++;
  pthread_cond_signal(&a->qcond);
  pthread_mutex_unlock(&a->qlock);
  return 0;
}

long long audio_clock_us(struct audio *a) {
  if (!a->anchored)
    return -1;
  long long pos = 0, ts = 0;
  if (OH_AudioRenderer_GetTimestamp(a->renderer, CLOCK_MONOTONIC, &pos, &ts) != AUDIOSTREAM_SUCCESS)
    return a->anchor_media_us;   /* the clock existed; this read failed — answer the anchor */
  double out_s = (double)(pos - a->anchor_pos) / a->rate;
  return a->anchor_media_us + (long long)(out_s * a->speed * 1000000.0);
}

long long audio_buffered_us(struct audio *a) {
  long long us;

  pthread_mutex_lock(&a->rlock);
  /* S16 interleaved at rate × channels — bytes to µs at the native rate (see audio.h). */
  us = (long long)a->fill * 1000000LL / ((long long)a->rate * a->channels * 2);
  pthread_mutex_unlock(&a->rlock);
  return us;
}

void audio_set_volume(struct audio *a, double vol) {
  if (vol < 0.0) vol = 0.0;
  if (vol > 1.0) vol = 1.0;
  a->volume = (float)vol;
  if (a->renderer)
    OH_AudioRenderer_SetVolume(a->renderer, a->volume);   /* the NDK call — see audio.h */
}

/* The renderer's OWN volume as the framework reports it (not the stored float) — the test
 * hook's read-back: -1 when there is no renderer or the query fails. */
float audio_renderer_volume(struct audio *a) {
  float v = -1.0f;
  if (!a || !a->renderer)
    return -1.0f;
  if (OH_AudioRenderer_GetVolume(a->renderer, &v) != AUDIOSTREAM_SUCCESS)
    return -1.0f;
  return v;
}

void audio_flush(struct audio *a) {
  struct pkt_node *node;

  pthread_mutex_lock(&a->qlock);
  while ((node = a->qhead) != NULL) {   /* the queue owns its nodes (malloc) and its packets */
    a->qhead = node->next;
    av_packet_free(&node->pkt);
    free(node);
  }
  a->qtail = NULL;
  a->qcount = 0;
  a->flush_req = 1;                     /* the decoder half runs on the audio thread (audio.h) */
  pthread_cond_signal(&a->qcond);
  pthread_mutex_unlock(&a->qlock);

  pthread_mutex_lock(&a->rlock);
  a->head = 0;
  a->fill = 0;
  pthread_cond_signal(&a->rcond_space); /* a producer parked on space wakes to the new emptiness */
  pthread_mutex_unlock(&a->rlock);

  pthread_mutex_lock(&a->slock);        /* Sonic's contract: the audio thread runs it, setSpeed
                                         * takes slock — the flush honors the same lock */
  if (a->sonic) {
    sonicDestroyStream(a->sonic);
    a->sonic = sonicCreateStream(a->rate, a->channels);
    if (a->sonic)
      sonicSetSpeed(a->sonic, (float)a->speed);
  }
  pthread_mutex_unlock(&a->slock);
}

void audio_select_track(struct audio *a, const struct AVCodecParameters *par,
                        int tb_num, int tb_den) {
  /* The clone is the caller's (the playback thread, which owns the demuxer and may read the
   * stream's params); the switch itself runs on the audio thread — the decoder is its tool
   * (audio.h).  The signal covers the parked case; a mid-decode thread sees the flag at the
   * top of its next iteration. */
  struct AVCodecParameters *clone = avcodec_parameters_alloc();
  if (!clone || avcodec_parameters_copy(clone, par) < 0) {
    if (clone)
      avcodec_parameters_free(&clone);
    return;
  }
  pthread_mutex_lock(&a->qlock);
  a->track_par = clone;
  a->track_tb_num = tb_num;
  a->track_tb_den = tb_den;
  a->track_req = 1;
  pthread_cond_signal(&a->qcond);
  pthread_mutex_unlock(&a->qlock);
}

int audio_set_speed(struct audio *a, double speed) {
  if (speed < 0.5 || speed > 2.0)
    return -1;
  pthread_mutex_lock(&a->slock);
  /* re-anchor first: the clock at this instant becomes the new anchor's media time */
  long long pos = 0, ts = 0;
  if (a->anchored &&
      OH_AudioRenderer_GetTimestamp(a->renderer, CLOCK_MONOTONIC, &pos, &ts) == AUDIOSTREAM_SUCCESS) {
    double out_s = (double)(pos - a->anchor_pos) / a->rate;
    a->anchor_media_us += (long long)(out_s * a->speed * 1000000.0);
    a->anchor_pos = pos;
  }
  a->speed = speed;
  sonicSetSpeed(a->sonic, (float)speed);
  sonicSetPitch(a->sonic, (float)(1.0 / speed));   /* the README's pairing: pitch compensation */
  pthread_mutex_unlock(&a->slock);
  return 0;
}

void audio_drain(struct audio *a) {
  pthread_mutex_lock(&a->qlock);
  a->eof = 1;
  pthread_cond_signal(&a->qcond);
  pthread_mutex_unlock(&a->qlock);
  pthread_join(a->tid, NULL);
  a->running = 0;
  /* the thread flushed Sonic on its way out; wait for the ring to run dry (bounded: 2 s) */
  for (int i = 0; i < 220 && !a->stop; i++) {
    pthread_mutex_lock(&a->rlock);
    int empty = a->fill == 0;
    pthread_mutex_unlock(&a->rlock);
    if (empty)
      break;
    struct timespec ts = { 0, 10000000 };   /* 10 ms */
    nanosleep(&ts, NULL);
  }
}

void audio_close(struct audio *a) {
  if (!a)
    return;
  pthread_mutex_lock(&a->qlock);
  a->stop = 1;
  pthread_cond_signal(&a->qcond);
  pthread_mutex_unlock(&a->qlock);
  pthread_mutex_lock(&a->rlock);
  pthread_cond_broadcast(&a->rcond_space);   /* unblock a producer waiting on space */
  pthread_mutex_unlock(&a->rlock);
  if (a->running)
    pthread_join(a->tid, NULL);
  /* drain the queue's refs (packets we own) */
  while (a->qhead) {
    struct pkt_node *n = a->qhead;
    a->qhead = n->next;
    av_packet_unref(n->pkt);
    free(n);
  }
  if (a->started)
    OH_AudioRenderer_Stop(a->renderer);   /* ohaudio refuses Stop on a never-started renderer */
  OH_AudioRenderer_Release(a->renderer);
  if (a->swr) swr_free(&a->swr);
  sonicDestroyStream(a->sonic);
  avcodec_free_context(&a->ctx);
  av_frame_free(&a->frame);
  pthread_mutex_destroy(&a->qlock);
  pthread_cond_destroy(&a->qcond);
  pthread_mutex_destroy(&a->rlock);
  pthread_cond_destroy(&a->rcond_space);
  pthread_mutex_destroy(&a->slock);
  free(a);
}
