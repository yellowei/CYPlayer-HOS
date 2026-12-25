/*
 * Task 2.2's decode layer — see decode.h for the shape and for what the spec asks for.
 * Task 2.3 added the second backend (decode_hw.c, the OH_AVCodec path) and the dispatch below;
 * the queue + window policy moved to decode_internal.h so the two backends share one copy of it.
 *
 * The split this file exists to make: a real pthread does the reading and the decoding, and
 * the queue between it and the caller is where the buffering window lives.  The window policy
 * runs on the producer side, because a buffer policy that runs on the consumer side is just a
 * consumer that stopped asking.
 *
 * Locking: one mutex, over the queue only (decode_internal.h).  The FFmpeg side (the format
 * context, the codec context, swresample, the frames) is touched by the decode thread and nobody
 * else — which is why av_read_frame is not a race here.  It is also why the real player wants one
 * demux thread feeding N queues rather than N threads each calling av_read_frame on the same
 * context; that fan-out is 2.8's, and this file is deliberately one stream per call until then.
 *
 * No allocation on the queue path: the queue is a fixed array of fixed-size records, so the
 * test exercises the policy and not our bookkeeping (the same rule demux.h states for the
 * probe).  The heap here is the decoder struct itself and swresample's own buffers.
 *
 * Video decode threading (fix-4k-hevc-playback D1): the software open below applies
 * video_threads.h's shared policy — FFmpeg's thread_count default is 1 (not auto); frame-
 * thread-capable VIDEO decoders get clamp(av_cpu_count(), 1, 4) frame threads, the same
 * policy as playback.c's prepare_core.  Audio streams opened through this same path are
 * untouched (the helper is a no-op on them).
 */
#include "decode.h"
#include "decode_internal.h"
#include "hw_backend.h"
#include "demux.h"
#include "video_threads.h"   /* fix-4k-hevc-playback D1: the shared video thread policy */

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

#include <libavformat/avformat.h>
#include <libavformat/avio.h>

#include <libavcodec/avcodec.h>
#include <libavcodec/codec.h>    /* AVCodec, avcodec_find_decoder */
#include <libavcodec/codec_id.h> /* enum AVCodecID — the dispatch names H264/H265 explicitly */
#include <libavcodec/codec_par.h> /* AVCodecParameters (codec_id on the stream) */
#include <libavcodec/packet.h>   /* AVPacket, av_packet_alloc/unref/free */

#include <libavutil/avutil.h>    /* AV_NOPTS_VALUE, av_get_picture_type_char, av_rescale_q */
#include <libavutil/channel_layout.h>
#include <libavutil/error.h>     /* AVERROR, AVERROR_EOF, av_strerror */
#include <libavutil/frame.h>
#include <libavutil/mathematics.h>
#include <libavutil/md5.h>
#include <libavutil/mem.h>
#include <libavutil/pixdesc.h>   /* av_get_pix_fmt_name */
#include <libavutil/rational.h>
#include <libavutil/samplefmt.h> /* av_get_sample_fmt_name */
#include <libswresample/swresample.h>

/* Big enough for any frame these decoders will hand over: 8192 samples x 8 channels x 2 bytes.
 * The goldens need 2048 (1024 samples, mono, s16) — the rest is headroom, so the size is a
 * bound and not a coincidence, and the check in audio_checksum has something to check against. */
#define S16_CAP (8192 * 8 * 2)

struct decoder {
  /* --- the queue + window policy, shared with the hardware backend (decode_internal.h).
         Producer = the decode thread (or the hardware backend's feeder), consumer =
         decode_stream's caller. --- */
  struct decode_queue q;

  /* --- the FFmpeg side: the decode thread only. --- */
  struct demux_source src;
  AVCodecContext *avctx;
  struct SwrContext *swr;
  AVFrame *frame;
  uint8_t *s16buf;
  int stream_index;
  int audio;
  AVRational tb;                /* the STREAM's time base — see fill_record */
  pthread_t th;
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

static void reason(char *err, size_t errlen, const char *what, int ret) {
  char av[128];

  av_strerror(ret, av, sizeof av);
  snprintf(err, errlen, "%s failed (%d: %s)", what, ret, av);
}

/* The frame's own fields, filled from the frame — the same fields ffprobe prints for a frame,
 * which is what the baseline is made of.  The checksum is computed by the caller before the
 * record goes into the queue: it belongs to the frame, not to the queue. */
static void fill_record(struct decoder *d, const AVFrame *f, struct decode_frame *rec) {
  const AVRational us = { 1, 1000000 };
  char buf[128];

  memset(rec, 0, sizeof *rec);

  /* Rescale by the STREAM's time base, not by AVFrame.time_base — and that is measured, not
   * stylistic: on device, using the frame's field gave 0 for every duration on every stream
   * (2026-10-22, the first run), because the decoder leaves it alone.  frame.h says so in so
   * many words — "by default ignored on input to encoders" — and ffprobe, which produced the
   * baseline, converts frame timestamps with st->time_base.  So this is the same conversion the
   * reference tool did, from the same number. */
  rec->pts_us = (f->pts == AV_NOPTS_VALUE) ? DECODE_NO_PTS
                                           : (long long)av_rescale_q(f->pts, d->tb, us);
  /* AVFrame.duration is "in the same units as pts, 0 if unknown" (frame.h) — so 0 here is the
   * decoder saying it does not know, which is exactly the AAC priming frame's case, and is why
   * the baseline drops duration for that frame instead of asserting a number for it. */
  rec->duration_us = (f->duration == 0 || d->tb.num <= 0 || d->tb.den <= 0)
                         ? 0
                         : (long long)av_rescale_q(f->duration, d->tb, us);
  rec->key = !!(f->flags & AV_FRAME_FLAG_KEY);

  if (d->audio) {
    rec->sample_rate = f->sample_rate;
    rec->channels = f->ch_layout.nb_channels;
    rec->nb_samples = f->nb_samples;
    put(rec->sample_fmt, sizeof rec->sample_fmt, av_get_sample_fmt_name(f->format));
    if (f->ch_layout.nb_channels > 0 &&
        av_channel_layout_describe(&f->ch_layout, buf, sizeof buf) > 0)
      put(rec->channel_layout, sizeof rec->channel_layout, buf);
  } else {
    rec->width = f->width;
    rec->height = f->height;
    put(rec->pix_fmt, sizeof rec->pix_fmt, av_get_pix_fmt_name(f->format));
    /* one character, as a string — ffprobe's pict_type is a string too, so both sides compare
     * strings. */
    rec->pict_type[0] = av_get_picture_type_char(f->pict_type);
    rec->pict_type[1] = '\0';
  }
}

/* MD5 over the frame's samples converted to s16, hex — the byte-for-byte equivalent of what
 * `framemd5` writes on the reference side.  That the two agree is measured, in
 * third_party/build/check-md5.sh; mono is what makes planar and packed coincide, and the
 * goldens' audio is mono.  A stereo golden would need the plane layout pinned down first.
 *
 * The channel count used for the byte math is the CONFIG's (avctx), because that is what
 * swresample honours; the metadata fields come from the frame.  They are the same for every
 * stream in the golden set, and writing down which is which is cheaper than being surprised. */
static void audio_checksum(struct decoder *d, const AVFrame *f, char *hex) {
  uint8_t digest[16];
  struct AVMD5 *md5;
  const uint8_t **in;
  uint8_t *out;
  int ch, n;
  size_t bytes, i;

  hex[0] = '\0';
  if (!d->swr || !d->s16buf || f->nb_samples <= 0)
    return;

  ch = d->avctx->ch_layout.nb_channels;
  if (ch <= 0)
    return;
  bytes = (size_t)f->nb_samples * (size_t)ch * 2;   /* s16, packed */
  if (bytes > S16_CAP)
    return;

  /* The frame's whole plane array, not a one-element copy: AAC hands over FLTP (planar), and a
   * single-pointer array makes swr read in[1] — uninitialised stack — for the right channel.
   * That was a real SIGSEGV on the x86_64 emulator (AudioTrack, 2026-12-06); audio.c has always
   * passed extended_data, which is why playback never hit it and decodeStream did. */
  if (av_sample_fmt_is_planar(f->format) && f->ch_layout.nb_channels > 0) {
    for (i = 0; i < (size_t)f->ch_layout.nb_channels; i++)
      if (!f->extended_data[i])
        return;
  }
  in = (const uint8_t **)f->extended_data;
  out = d->s16buf;
  n = swr_convert(d->swr, &out, f->nb_samples, in, f->nb_samples);
  if (n <= 0)
    return;
  bytes = (size_t)n * (size_t)ch * 2;   /* swr buffers internally and reports what it wrote */
  if (bytes > S16_CAP)
    return;

  md5 = av_md5_alloc();
  if (!md5)
    return;
  av_md5_init(md5);
  av_md5_update(md5, d->s16buf, bytes);
  av_md5_final(md5, digest);           /* writes av_md5_size bytes, which is 16 */
  av_freep(&md5);
  for (i = 0; i < 16; i++)
    snprintf(hex + i * 2, 3, "%02x", digest[i]);
}

/* Drain whatever the decoder has ready.  FFmpeg's documented loop, run from both sides of the
 * send: after a packet it took, and after a send that asked for room. */
static void drain(struct decoder *d) {
  struct decode_frame rec;
  int ret;

  for (;;) {
    ret = avcodec_receive_frame(d->avctx, d->frame);
    if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF)
      return;
    if (ret < 0)
      return;
    fill_record(d, d->frame, &rec);
    if (d->audio)
      audio_checksum(d, d->frame, rec.checksum);
    av_frame_unref(d->frame);
    dq_push(&d->q, &rec);
  }
}

static int stopped(struct decoder *d) {
  int s;

  pthread_mutex_lock(&d->q.m);
  s = d->q.stop;
  pthread_mutex_unlock(&d->q.m);
  return s;
}

static void decode_thread(struct decoder *d) {
  AVPacket *pkt;
  int ret;

  pkt = av_packet_alloc();
  if (!pkt) {
    dq_eof(&d->q);
    return;
  }

  while (!stopped(d)) {
    ret = av_read_frame(d->src.fmt, pkt);
    if (ret == AVERROR_EOF)
      break;
    if (ret < 0)
      break;
    if (pkt->stream_index == d->stream_index) {
      /* The documented send/receive pair: a send that returns EAGAIN means the decoder is
       * full, so drain it and send again — the packet is not consumed in that case, which is
       * the part that is easy to get wrong and quietly drop frames. */
      for (;;) {
        ret = avcodec_send_packet(d->avctx, pkt);
        if (ret == 0) {
          drain(d);
          break;
        }
        if (ret != AVERROR(EAGAIN))
          break;                        /* a real error: give up on this packet */
        drain(d);
        if (stopped(d))
          break;
      }
    }
    av_packet_unref(pkt);
  }

  /* Flush: send the NULL packet and drain what the decoder was holding.  Without this the last
   * few frames of any stream with latency never reach the queue — and a baseline that stops at
   * frame 100 of 200 would not notice for three days. */
  if (!stopped(d) && avcodec_send_packet(d->avctx, NULL) >= 0)
    drain(d);

  dq_eof(&d->q);

  av_packet_free(&pkt);
}

/* pthread_start wants this signature; the real work is in decode_thread. */
static void *decode_thread_start(void *opaque) {
  decode_thread((struct decoder *)opaque);
  return NULL;
}

int decode_stream(const char *url, int stream_index, double window_min_s, double window_max_s,
                  unsigned int cap, int use_hw, struct decode_result *out, char *err,
                  size_t errlen) {
  struct decoder *d;
  struct hw_decoder *hw = NULL;
  const AVStream *st;
  const AVCodec *codec;
  double eff_max;
  int hw_run = 0;
  int ret;

  memset(out, 0, sizeof *out);
  err[0] = '\0';

  if (!url || !url[0]) {
    snprintf(err, errlen, "no url given");
    return -1;
  }
  if (cap == 0 || cap > DECODE_CAP) {
    snprintf(err, errlen, "cap must be 1..%d", DECODE_CAP);
    return -1;
  }

  d = calloc(1, sizeof *d);   /* ~24 KB, calloc so every field starts clean */
  if (!d) {
    snprintf(err, errlen, "out of memory");
    return -1;
  }

  if (demux_open(url, &d->src, err, errlen) != 0) {   /* demux_open wrote the reason */
    free(d);
    return -1;
  }

  if (stream_index < 0 || (unsigned int)stream_index >= d->src.fmt->nb_streams) {
    snprintf(err, errlen, "no stream %d (this source has %u)", stream_index,
             d->src.fmt->nb_streams);
    goto fail_free;
  }
  st = d->src.fmt->streams[stream_index];
  d->stream_index = stream_index;
  d->audio = (st->codecpar->codec_type == AVMEDIA_TYPE_AUDIO);
  d->tb = st->time_base;   /* taken after find_stream_info, which is what demux_open ran — the
                              same point ffprobe reads it from */

  /* The spec's rule, and the only arithmetic in this file: max < min means 2 x min.  0/0 stays
   * 0, which decode.h defines as "no ceiling" — the baseline run's setting.  The lower bound is
   * NOT doubled by it; it stays the lower bound, and the rule only ever moves the ceiling.
   * The queue itself — and the policy that runs on it — is decode_internal.h's, shared with the
   * hardware backend. */
  eff_max = window_max_s;
  if (window_min_s > 0 && window_max_s > 0 && window_max_s < window_min_s)
    eff_max = 2.0 * window_min_s;
  dq_init(&d->q, (long long)(window_min_s * 1000000.0), (long long)(eff_max * 1000000.0));

  /* --- the dispatch (task 2.3).  The hardware path applies to D6's two codecs and nothing
     else; on them, an init failure falls back to software for this run and reports the event
     once (stats.fell_back) — the spec's 不中断播放, so the run continues here rather than
     returning.  On any other codec the request is a no-op and no event fires: nothing failed.
     The ladder runs synchronously inside hw_backend_open — every one of its calls answers on
     the spot — so this decision is made before a single extra thread exists. --- */
  if (use_hw && (st->codecpar->codec_id == AV_CODEC_ID_H264 ||
                 st->codecpar->codec_id == AV_CODEC_ID_H265)) {
    int step = hw_backend_open(&hw, &d->q, &d->src, stream_index);
    if (step == -1) {
      hw_run = 1;
    } else if (step == -2) {
      snprintf(err, errlen, "hardware backend: out of memory");   /* ours, not the framework's */
      goto fail_queue;
    } else {
      out->stats.fell_back = 1;     /* the event, reported once — then the software path below */
      if (step == HW_STEP_BUFFERS &&
          av_seek_frame(d->src.fmt, stream_index,
                        st->start_time >= 0 ? st->start_time : 0, AVSEEK_FLAG_BACKWARD) < 0) {
        /* The probe read the stream's first packet to ask its question, and on this path that
         * packet is gone — the software decoder would start at the second one and miss frame 0
         * (measured 2026-10-23: the first frame came back at pts 1000000 — the next IDR — with
         * everything before it undecodable without the lost reference).  Rewind before the
         * software path runs. */
        snprintf(err, errlen, "hardware fallback: cannot rewind the demuxer");
        goto fail_queue;
      }
    }
  }

  if (!hw_run) {
    codec = avcodec_find_decoder(st->codecpar->codec_id);
    /* AAC: prefer the fixed-point decoder.  The float `aac` decoder's NEON/x86 asm postures
     * are not bit-exact with each other (measured 2026-12-25: golden.mp4 audio frame 7 hashes
     * differently on the arm64 device vs the x86 reference), so a float-decoded checksum can
     * never be a stable cross-asm baseline.  `aac_fixed` is the spec's fixed-point decoder and
     * IS deterministic per spec — the golden baseline (golden-frames.sh) is generated with it,
     * and this keeps decodeStream's audio checksum equal to that baseline on every target. */
    if (st->codecpar->codec_id == AV_CODEC_ID_AAC) {
      const AVCodec *fixed = avcodec_find_decoder_by_name("aac_fixed");
      if (fixed)
        codec = fixed;
    }
    if (!codec) {
      snprintf(err, errlen, "no decoder for codec id %d", (int)st->codecpar->codec_id);
      goto fail_queue;
    }

    d->avctx = avcodec_alloc_context3(codec);
    if (!d->avctx) {
      snprintf(err, errlen, "out of memory");
      goto fail_queue;
    }
    if ((ret = avcodec_parameters_to_context(d->avctx, st->codecpar)) < 0) {
      reason(err, errlen, "avcodec_parameters_to_context", ret);
      goto fail_sw;
    }
    /* D1: the same policy as the playback pipeline (video_threads.h).  decode_stream also
     * opens AUDIO streams — the helper is a no-op on them and on non-frame-thread codecs. */
    video_threads_apply(d->avctx, codec);
    if ((ret = avcodec_open2(d->avctx, codec, NULL)) < 0) {
      reason(err, errlen, "avcodec_open2", ret);
      goto fail_sw;
    }
    d->frame = av_frame_alloc();
    if (!d->frame) {
      snprintf(err, errlen, "out of memory");
      goto fail_sw;
    }

    if (d->audio) {
      if ((ret = swr_alloc_set_opts2(&d->swr, &d->avctx->ch_layout, AV_SAMPLE_FMT_S16,
                                     d->avctx->sample_rate, &d->avctx->ch_layout,
                                     d->avctx->sample_fmt, d->avctx->sample_rate, 0, NULL)) < 0) {
        reason(err, errlen, "swr_alloc_set_opts2", ret);
        goto fail_sw;
      }
      if ((ret = swr_init(d->swr)) < 0) {
        reason(err, errlen, "swr_init", ret);
        goto fail_sw;
      }
      d->s16buf = av_mallocz(S16_CAP);
      if (!d->s16buf) {
        snprintf(err, errlen, "out of memory");
        goto fail_sw;
      }
    }
  }

  /* --- the producer: one thread per call, whichever backend runs. --- */
  if (hw_run) {
    if (hw_backend_start(hw) != 0) {     /* the backend freed itself on failure */
      snprintf(err, errlen, "hardware backend: pthread_create failed");
      goto fail_sw;
    }
  } else if (pthread_create(&d->th, NULL, decode_thread_start, d) != 0) {
    snprintf(err, errlen, "pthread_create failed");
    goto fail_sw;
  }

  /* THE CONSUMER DRAINS WHEN THE QUEUE IS FULL OR THE PRODUCER IS DONE — not on every push.
   * That rule is load-bearing, not tidiness: a consumer that wakes on every push keeps the
   * queue near empty, the buffered duration never reaches the ceiling, and the shrink policy is
   * dead code reporting zero forever.  Draining in batches is what lets the producer run ahead,
   * and running ahead is the only condition under which the ceiling can be exceeded at all.  In
   * the real player the running-ahead comes free, because the consumer there is the playback
   * clock and a clock is slow by construction; here the consumer is a test, so the running-ahead
   * has to come from the drain rule instead.
   *
   * Both wake conditions need to exist for the same reason: a run with no ceiling fills the
   * queue to capacity and blocks the producer, and a run that ends early has a partial queue
   * that would never be drained by a full-queue rule alone. */
  pthread_mutex_lock(&d->q.m);
  while (out->nb_frames < cap && !d->q.stop) {
    while (!d->q.eof && d->q.count < DECODE_QUEUE_MAX)
      pthread_cond_wait(&d->q.cv_data, &d->q.m);
    while (d->q.count > 0 && out->nb_frames < cap) {
      out->frames[out->nb_frames++] = d->q.slot[d->q.head];
      d->q.buffered_us -= d->q.slot[d->q.head].duration_us;
      d->q.head = (d->q.head + 1) % DECODE_QUEUE_MAX;
      d->q.count--;
    }
    pthread_cond_broadcast(&d->q.cv_space);   /* the producer may be blocked at capacity */
    if (d->q.eof && d->q.count == 0)
      break;
  }
  d->q.stop = 1;
  pthread_cond_broadcast(&d->q.cv_space);
  pthread_cond_signal(&d->q.cv_data);
  out->stats.window_min_us    = d->q.window_min_us;
  out->stats.window_max_us    = d->q.window_max_us;
  out->stats.peak_buffered_us = d->q.peak_buffered_us;
  out->stats.dropped_nonkey   = d->q.dropped_nonkey;
  out->stats.shrank           = d->q.shrank;
  /* fell_back was set during the dispatch, before the run — it is the event, reported once */
  pthread_mutex_unlock(&d->q.m);

  if (hw_run) {
    int hw_failed;
    hw_backend_stop(hw);          /* wake the feeder's waits, then it tears the codec down */
    hw_failed = hw_backend_failed(hw);
    hw_backend_join(hw);
    if (hw_failed) {
      /* The decoder opened (ladder + first buffer probe passed) but failed on the stream
       * itself — e.g. a profile the hardware cannot decode, like the 4:4:4 / RGB goldens —
       * or hit a decoder error mid-run.  不中断播放: rerun the whole stream on software from a
       * fresh demuxer and report the fallback event once. */
      dq_destroy(&d->q);
      demux_close(&d->src);
      free(d);
      memset(out, 0, sizeof *out);
      if (decode_stream(url, stream_index, window_min_s, window_max_s, cap, 0, out, err,
                        errlen) != 0)
        return -1;
      out->stats.fell_back = 1;
      return 0;
    }
  } else {
    pthread_join(d->th, NULL);
  }

  dq_destroy(&d->q);
  if (d->swr)
    swr_free(&d->swr);
  if (d->s16buf)
    av_freep(&d->s16buf);
  if (d->frame)
    av_frame_free(&d->frame);
  if (d->avctx)
    avcodec_free_context(&d->avctx);
  demux_close(&d->src);
  free(d);
  return 0;

fail_sw:
  if (d->swr)
    swr_free(&d->swr);
  if (d->s16buf)
    av_freep(&d->s16buf);
  if (d->frame)
    av_frame_free(&d->frame);
  if (d->avctx)
    avcodec_free_context(&d->avctx);
fail_queue:
  dq_destroy(&d->q);
fail_free:
  demux_close(&d->src);
  free(d);
  return -1;
}
