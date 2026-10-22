/*
 * Task 2.2's decode layer — see decode.h for the shape and for what the spec asks for.
 *
 * The split this file exists to make: a real pthread does the reading and the decoding, and
 * the queue between it and the caller is where the buffering window lives.  The window policy
 * runs on the producer side, because a buffer policy that runs on the consumer side is just a
 * consumer that stopped asking.
 *
 * Locking: one mutex, over the queue only.  The FFmpeg side (the format context, the codec
 * context, swresample, the frames) is touched by the decode thread and nobody else — which is
 * why av_read_frame is not a race here.  It is also why the real player wants one demux thread
 * feeding N queues rather than N threads each calling av_read_frame on the same context; that
 * fan-out is 2.8's, and this file is deliberately one stream per call until then.
 *
 * No allocation on the queue path: the queue is a fixed array of fixed-size records, so the
 * test exercises the policy and not our bookkeeping (the same rule demux.h states for the
 * probe).  The heap here is the decoder struct itself and swresample's own buffers.
 */
#include "decode.h"
#include "demux.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

#include <libavformat/avformat.h>
#include <libavformat/avio.h>

#include <libavcodec/avcodec.h>
#include <libavcodec/codec.h>    /* AVCodec, avcodec_find_decoder */
#include <libavcodec/codec_id.h> /* enum AVCodecID */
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
  /* --- the queue.  Producer = the decode thread, consumer = decode_stream's caller. --- */
  struct decode_frame slot[DECODE_QUEUE_MAX];
  int head, count;
  long long buffered_us;
  long long window_min_us;      /* the lower bound; feeds the max < min rule, see decode.h */
  long long window_max_us;      /* EFFECTIVE ceiling, after the max < min rule; 0 = none */
  long long peak_buffered_us;
  long long dropped_nonkey;
  int shrank;
  int eof;                      /* producer is done; set under the mutex before signalling */
  int stop;                     /* consumer is done; set under the mutex */
  pthread_mutex_t m;
  pthread_cond_t cv_space;      /* producer waits here at capacity */
  pthread_cond_t cv_data;       /* consumer waits here when nothing is queued */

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
  const uint8_t *in[1];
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

  in[0] = f->extended_data[0];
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

/* Queue one record, applying the window policy on the way in.  Returns 1 if it was queued,
 * 0 if the policy dropped it.  decode.h has the policy in prose; the parts of it that are the
 * spec's are marked, and so is the part that is a measurement. */
static int push(struct decoder *d, const struct decode_frame *rec) {
  int dropped = 0;

  pthread_mutex_lock(&d->m);
  if (!d->stop && d->window_max_us > 0 &&
      d->buffered_us + rec->duration_us > d->window_max_us) {
    d->shrank = 1;                       /* the policy fired — the observable half of 2.2 */
    if (!rec->key) {
      d->dropped_nonkey++;               /* the spec's lever: drop non-key data */
      dropped = 1;
    } else {
      /* A key frame is kept and evicts from the oldest end.  A key frame at the head stops the
       * shrink — dropping it would orphan every frame behind it that was decoded against it. */
      while (d->count > 0 && d->buffered_us + rec->duration_us > d->window_max_us) {
        if (d->slot[d->head].key)
          break;
        d->buffered_us -= d->slot[d->head].duration_us;
        d->head = (d->head + 1) % DECODE_QUEUE_MAX;
        d->count--;
        d->dropped_nonkey++;
      }
    }
  }

  if (!dropped && !d->stop) {
    while (d->count == DECODE_QUEUE_MAX && !d->stop)
      pthread_cond_wait(&d->cv_space, &d->m);   /* capacity, not a byte budget */
    if (!d->stop) {
      int tail = (d->head + d->count) % DECODE_QUEUE_MAX;

      d->slot[tail] = *rec;
      d->count++;
      d->buffered_us += rec->duration_us;
      if (d->buffered_us > d->peak_buffered_us)
        d->peak_buffered_us = d->buffered_us;
      pthread_cond_signal(&d->cv_data);
    }
  }
  pthread_mutex_unlock(&d->m);
  return !dropped;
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
    push(d, &rec);
  }
}

static int stopped(struct decoder *d) {
  int s;

  pthread_mutex_lock(&d->m);
  s = d->stop;
  pthread_mutex_unlock(&d->m);
  return s;
}

static void decode_thread(struct decoder *d) {
  AVPacket *pkt;
  int ret;

  pkt = av_packet_alloc();
  if (!pkt) {
    pthread_mutex_lock(&d->m);
    d->eof = 1;
    pthread_cond_signal(&d->cv_data);
    pthread_mutex_unlock(&d->m);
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

  pthread_mutex_lock(&d->m);
  d->eof = 1;
  pthread_cond_signal(&d->cv_data);
  pthread_mutex_unlock(&d->m);

  av_packet_free(&pkt);
}

/* pthread_start wants this signature; the real work is in decode_thread. */
static void *decode_thread_start(void *opaque) {
  decode_thread((struct decoder *)opaque);
  return NULL;
}

int decode_stream(const char *url, int stream_index, double window_min_s, double window_max_s,
                  unsigned int cap, struct decode_result *out, char *err, size_t errlen) {
  struct decoder *d;
  const AVStream *st;
  const AVCodec *codec;
  double eff_max;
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
    goto fail_src;
  }
  st = d->src.fmt->streams[stream_index];
  d->stream_index = stream_index;
  d->audio = (st->codecpar->codec_type == AVMEDIA_TYPE_AUDIO);
  d->tb = st->time_base;   /* taken after find_stream_info, which is what demux_open ran — the
                              same point ffprobe reads it from */

  codec = avcodec_find_decoder(st->codecpar->codec_id);
  if (!codec) {
    snprintf(err, errlen, "no decoder for codec id %d", (int)st->codecpar->codec_id);
    goto fail_src;
  }

  d->avctx = avcodec_alloc_context3(codec);
  if (!d->avctx) {
    snprintf(err, errlen, "out of memory");
    goto fail_src;
  }
  if ((ret = avcodec_parameters_to_context(d->avctx, st->codecpar)) < 0) {
    reason(err, errlen, "avcodec_parameters_to_context", ret);
    goto fail_codec;
  }
  if ((ret = avcodec_open2(d->avctx, codec, NULL)) < 0) {
    reason(err, errlen, "avcodec_open2", ret);
    goto fail_codec;
  }
  d->frame = av_frame_alloc();
  if (!d->frame) {
    snprintf(err, errlen, "out of memory");
    goto fail_codec;
  }

  if (d->audio) {
    if ((ret = swr_alloc_set_opts2(&d->swr, &d->avctx->ch_layout, AV_SAMPLE_FMT_S16,
                                   d->avctx->sample_rate, &d->avctx->ch_layout,
                                   d->avctx->sample_fmt, d->avctx->sample_rate, 0, NULL)) < 0) {
      reason(err, errlen, "swr_alloc_set_opts2", ret);
      goto fail_frame;
    }
    if ((ret = swr_init(d->swr)) < 0) {
      reason(err, errlen, "swr_init", ret);
      goto fail_frame;
    }
    d->s16buf = av_mallocz(S16_CAP);
    if (!d->s16buf) {
      snprintf(err, errlen, "out of memory");
      goto fail_frame;
    }
  }

  /* The spec's rule, and the only arithmetic in this file: max < min means 2 x min.  0/0 stays
   * 0, which decode.h defines as "no ceiling" — the baseline run's setting.  The lower bound is
   * NOT doubled by it; it stays the lower bound, and the rule only ever moves the ceiling. */
  d->window_min_us = (long long)(window_min_s * 1000000.0);
  eff_max = window_max_s;
  if (window_min_s > 0 && window_max_s > 0 && window_max_s < window_min_s)
    eff_max = 2.0 * window_min_s;
  d->window_max_us = (long long)(eff_max * 1000000.0);

  pthread_mutex_init(&d->m, NULL);
  pthread_cond_init(&d->cv_space, NULL);
  pthread_cond_init(&d->cv_data, NULL);

  if (pthread_create(&d->th, NULL, decode_thread_start, d) != 0) {
    snprintf(err, errlen, "pthread_create failed");
    goto fail_sync;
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
  pthread_mutex_lock(&d->m);
  while (out->nb_frames < cap && !d->stop) {
    while (!d->eof && d->count < DECODE_QUEUE_MAX)
      pthread_cond_wait(&d->cv_data, &d->m);
    while (d->count > 0 && out->nb_frames < cap) {
      out->frames[out->nb_frames++] = d->slot[d->head];
      d->buffered_us -= d->slot[d->head].duration_us;
      d->head = (d->head + 1) % DECODE_QUEUE_MAX;
      d->count--;
    }
    pthread_cond_broadcast(&d->cv_space);   /* the producer may be blocked at capacity */
    if (d->eof && d->count == 0)
      break;
  }
  d->stop = 1;
  pthread_cond_broadcast(&d->cv_space);
  pthread_cond_signal(&d->cv_data);
  out->stats.window_min_us    = d->window_min_us;
  out->stats.window_max_us    = d->window_max_us;
  out->stats.peak_buffered_us = d->peak_buffered_us;
  out->stats.dropped_nonkey   = d->dropped_nonkey;
  out->stats.shrank           = d->shrank;
  pthread_mutex_unlock(&d->m);

  pthread_join(d->th, NULL);

  pthread_cond_destroy(&d->cv_data);
  pthread_cond_destroy(&d->cv_space);
  pthread_mutex_destroy(&d->m);
  if (d->swr)
    swr_free(&d->swr);
  if (d->s16buf)
    av_freep(&d->s16buf);
  av_frame_free(&d->frame);
  avcodec_free_context(&d->avctx);
  demux_close(&d->src);
  free(d);
  return 0;

fail_sync:
  pthread_cond_destroy(&d->cv_data);
  pthread_cond_destroy(&d->cv_space);
  pthread_mutex_destroy(&d->m);
  if (d->swr)
    swr_free(&d->swr);
  if (d->s16buf)
    av_freep(&d->s16buf);
fail_frame:
  if (d->frame)
    av_frame_free(&d->frame);
fail_codec:
  if (d->avctx)
    avcodec_free_context(&d->avctx);
fail_src:
  demux_close(&d->src);
  free(d);
  return -1;
}
