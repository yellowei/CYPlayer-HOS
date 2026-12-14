/*
 * Task 2.9 — see subtitles.h for what this layer is for and for the measured facts the
 * baseline records (the +23 ms offset, the strip confirmation, the seek-from-the-point
 * behavior).  This file is the mechanism: open through demux_open, decode the stream's
 * packets, strip, report.
 *
 * The decoder is found by codec id, so ASS/SSA, mov_text and WebVTT all come through the
 * same door — the archive carries assdec.o, ass.o, ass_split.o, movtextdec.o, webvttdec.o
 * and srtdec.o (verified against the archive members, not recalled), and libavcodec is
 * whole-archived at link time, so the decoders are registered.  The stripping only fires on
 * SUBTITLE_ASS rects (the raw dialogue text with the override codes still in it — see the
 * header); text rects from the other decoders pass through, and for them stripping is the
 * no-op the spec's parenthetical says it is.
 */
#include "subtitles.h"
#include "demux.h"

#include <stdio.h>
#include <string.h>

#include <libavformat/avformat.h>

#include <libavcodec/avcodec.h>   /* AVSubtitle, AVSubtitleRect, avcodec_decode_subtitle2 */
#include <libavcodec/codec.h>     /* AVCodec, AVMediaType, avcodec_find_decoder */
#include <libavcodec/codec_id.h>  /* enum AVCodecID on codecpar */
#include <libavcodec/codec_par.h> /* AVCodecParameters */
#include <libavcodec/packet.h>    /* AVPacket */

#include <libavutil/avutil.h>     /* AV_TIME_BASE */
#include <libavutil/dict.h>
#include <libavutil/error.h>
#include <libavutil/mathematics.h> /* av_rescale_q */
#include <libavutil/rational.h>    /* AV_TIME_BASE_Q */

#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

/* Drop {\...} override groups, map \N (and \n) to newlines, pass everything else through —
 * the header states why this is ours and where the behavior was measured.  An unterminated
 * '{' copies the rest literally: a parser that swallows the remainder on a stray brace would
 * fail silently, and silent is the last thing a baseline wants. */
/* The packet carries the FULL event line — the field list is the one the reference's own
 * ff_ass_split_dialog parses (ass_split.c:436): ReadOrder,Layer,Style,Name,MarginL,MarginR,
 * MarginV,Effect,Text — eight commas, Text is the remainder (measured on the fixture:
 * "0,0,Golden,,0,0,0,,GOLDEN-CUE-ONE").  A line with fewer commas is taken whole, because
 * some sources hand the text alone.  The fixture's {\pos(192,240)} comma lives INSIDE Text,
 * so counting from the left is the only direction that works. */
static const char *ass_event_text(const char *line) {
  const char *p = line;
  int commas = 0;

  while (*p && commas < 8) {
    if (*p == ',')
      commas++;
    p++;
  }
  return commas >= 8 ? p : line;
}

static void strip_ass_text(const char *raw, char *out, size_t outsz) {
  size_t o = 0;
  const char *p;

  if (outsz == 0)
    return;
  if (!raw) {
    out[0] = '\0';
    return;
  }
  p = raw;
  while (*p && o + 1 < outsz) {
    if (*p == '{') {
      const char *e = strchr(p, '}');
      if (e) {
        p = e + 1;
        continue;
      }
    }
    if (*p == '\\' && (p[1] == 'N' || p[1] == 'n')) {
      out[o++] = '\n';
      p += 2;
      continue;
    }
    out[o++] = *p++;
  }
  out[o] = '\0';
}

/* One AVSubtitle → one event.  Multiple rects are joined with \n — the reference's srt
 * output shows the two-line spa cue as ONE block with two lines, and the baseline records
 * that shape (header).  Times arrive as arguments — the caller owns them (see the loop: the
 * packet is the source for ASS); the house unit is microseconds. */
static void add_event(struct sub_track *out, const AVSubtitle *sub, long long start_us,
                      long long end_us) {
  struct sub_event *ev = &out->events[out->nb_events];
  char stripped[SUB_TEXT_MAX];
  const char *src;
  size_t o = 0;
  unsigned int i;
  int n;

  if (out->nb_events >= SUB_MAX_EVENTS || sub->num_rects == 0)
    return;

  for (i = 0; i < sub->num_rects; i++) {
    const AVSubtitleRect *r = sub->rects[i];
    /* assdec fills `ass` with the raw dialogue line and leaves `text` NULL; the other
     * decoders fill `text` and leave `ass` NULL (both read off the sources).  A guard that
     * only knows `text` skips every ASS rect — measured, that was this golden's second red:
     * times right, text empty. */
    if (!r || (!r->ass && !r->text))
      continue;
    if (r->type == SUBTITLE_ASS) {
      strip_ass_text(ass_event_text(r->ass ? r->ass : r->text), stripped, sizeof stripped);
      src = stripped;
    } else {
      src = r->text;
    }
    if (o && o + 1 < SUB_TEXT_MAX)
      ev->text[o++] = '\n';   /* the join between rects — see the header */
    n = snprintf(ev->text + o, SUB_TEXT_MAX - o, "%s", src);
    if (n < 0)
      break;
    o += (size_t)n;
    if (o >= SUB_TEXT_MAX - 1) {   /* truncated — the fixture's longest cue is a third of this */
      o = SUB_TEXT_MAX - 1;
      break;
    }
  }
  ev->text[o] = '\0';
  ev->start_us = start_us;
  ev->end_us = end_us;
  out->nb_events++;
}

int subtitles_parse(const char *url, int stream_index, long long start_us,
                    struct sub_track *out, char *err, size_t errlen) {
  struct demux_source src;
  AVStream *st;
  const AVCodec *codec;
  AVCodecContext *avctx = NULL;
  AVPacket *pkt = NULL;
  AVDictionaryEntry *lang;
  int got, ret;

  err[0] = '\0';
  memset(out, 0, sizeof *out);

  if (demux_open(url, &src, err, errlen) != 0)
    return -1;

  if (stream_index < 0 || (unsigned int)stream_index >= src.fmt->nb_streams) {
    snprintf(err, errlen, "no stream %d in %s", stream_index, url);
    goto fail;
  }
  st = src.fmt->streams[stream_index];
  if (st->codecpar->codec_type != AVMEDIA_TYPE_SUBTITLE) {
    snprintf(err, errlen, "stream %d is not a subtitle stream", stream_index);
    goto fail;
  }
  lang = av_dict_get(st->metadata, "language", NULL, 0);
  snprintf(out->language, sizeof out->language, "%s", lang ? lang->value : "");
  out->stream_index = stream_index;

  codec = avcodec_find_decoder(st->codecpar->codec_id);
  if (!codec) {
    snprintf(err, errlen, "no decoder for codec id %d", (int)st->codecpar->codec_id);
    goto fail;
  }
  avctx = avcodec_alloc_context3(codec);
  pkt = av_packet_alloc();
  if (!avctx || !pkt) {
    snprintf(err, errlen, "out of memory");
    goto fail;
  }
  if ((ret = avcodec_parameters_to_context(avctx, st->codecpar)) < 0) {
    snprintf(err, errlen, "avcodec_parameters_to_context: %s", av_err2str(ret));
    goto fail;
  }
  /* avcodec_parameters_to_context copies neither time_base NOR pkt_timebase — the caller sets
   * them, and the CLI does exactly this.  The field that matters is pkt_timebase: it is what
   * avcodec_decode_subtitle2 reads (decode.c:1013) before it will rescale packet pts into
   * sub->pts at all.  Without it every ASS event comes back with pts = AV_NOPTS_VALUE —
   * measured on device, the golden's first red: text right, times at INT64_MIN. */
  avctx->time_base = st->time_base;
  avctx->pkt_timebase = st->time_base;
  if ((ret = avcodec_open2(avctx, codec, NULL)) < 0) {
    snprintf(err, errlen, "avcodec_open2: %s", av_err2str(ret));
    goto fail;
  }

  /* The seek-alignment path.  No AVSEEK_FLAG_BACKWARD — the header states why (measured on
   * the reference: the covering event is not re-decoded after an input-level seek). */
  if (start_us > 0) {
    int64_t ts = av_rescale_q(start_us, AV_TIME_BASE_Q, st->time_base);
    if ((ret = av_seek_frame(src.fmt, stream_index, ts, 0)) < 0) {
      snprintf(err, errlen, "av_seek_frame: %s", av_err2str(ret));
      goto fail;
    }
    avcodec_flush_buffers(avctx);
  }

  for (;;) {
    AVSubtitle sub;
    ret = av_read_frame(src.fmt, pkt);
    if (ret == AVERROR_EOF)
      break;
    if (ret < 0) {
      snprintf(err, errlen, "av_read_frame: %s", av_err2str(ret));
      goto fail;
    }
    if (pkt->stream_index != stream_index) {
      av_packet_unref(pkt);
      continue;
    }
    got = 0;
    if ((ret = avcodec_decode_subtitle2(avctx, &sub, &got, pkt)) < 0) {
      av_packet_unref(pkt);
      snprintf(err, errlen, "avcodec_decode_subtitle2: %s", av_err2str(ret));
      goto fail;
    }
    if (got) {
      /* Timing comes from the PACKET — the ass decoder fills only the rect (assdec.c, read
       * it), and the container carries the event's real span: measured on the reference,
       * pts 0.523/2.523/4.523/6.523 s with duration 1.5 s — the +23 ms the baseline records
       * lives in the container, not in libass.  A decoder that DOES fill a display window
       * (movtext/webvtt/srt) fills it in ms relative to packet pts — when one is present it
       * wins; otherwise the packet's own span is the event. */
      long long base_us = av_rescale_q(pkt->pts, st->time_base, AV_TIME_BASE_Q);
      long long start_us = base_us + (long long)sub.start_display_time * 1000;
      long long end_us = (sub.start_display_time || sub.end_display_time)
                       ? base_us + (long long)sub.end_display_time * 1000
                       : base_us + av_rescale_q(pkt->duration, st->time_base, AV_TIME_BASE_Q);
      add_event(out, &sub, start_us, end_us);
      avsubtitle_free(&sub);
    }
    av_packet_unref(pkt);
    if (out->nb_events >= SUB_MAX_EVENTS)
      break;
  }

  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "subtitles: %s stream %d from %lld us -> %u events", url, stream_index,
               start_us, out->nb_events);

  av_packet_free(&pkt);
  avcodec_free_context(&avctx);
  demux_close(&src);
  return 0;

fail:
  if (pkt)
    av_packet_free(&pkt);
  if (avctx)
    avcodec_free_context(&avctx);
  demux_close(&src);
  OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "subtitles: %s", err);
  return -1;
}

/* Task 3.6's live path — the header states the contract.  Same strip, same join, same
 * absolute-time rule as add_event above (the golden validated those; this is the same code
 * reached from the playback loop instead of from a one-shot parse). */
int subtitles_event_from_packet(const AVPacket *pkt, const AVSubtitle *sub,
                                AVRational time_base,
                                long long *start_us, long long *end_us,
                                char *out, size_t outlen) {
  char stripped[SUB_TEXT_MAX];
  const char *src;
  size_t o = 0;
  unsigned int i;
  int n;
  long long base_us;

  if (sub->num_rects == 0) {
    out[0] = '\0';
    return 0;
  }
  base_us = av_rescale_q(pkt->pts, time_base, AV_TIME_BASE_Q);
  *start_us = base_us + (long long)sub->start_display_time * 1000;
  *end_us = (sub->start_display_time || sub->end_display_time)
          ? base_us + (long long)sub->end_display_time * 1000
          : base_us + av_rescale_q(pkt->duration, time_base, AV_TIME_BASE_Q);

  for (i = 0; i < sub->num_rects; i++) {
    const AVSubtitleRect *r = sub->rects[i];
    if (!r || (!r->ass && !r->text))
      continue;
    if (r->type == SUBTITLE_ASS) {
      strip_ass_text(ass_event_text(r->ass ? r->ass : r->text), stripped, sizeof stripped);
      src = stripped;
    } else {
      src = r->text;
    }
    if (!src || !src[0])
      continue;
    if (o && o + 1 < outlen)
      out[o++] = '\n';                    /* the join between rects — see the header */
    n = snprintf(out + o, outlen - o, "%s", src);
    if (n < 0)
      break;
    o += (size_t)n;
    if (o >= outlen - 1) {
      o = outlen - 1;
      break;
    }
  }
  out[o] = '\0';
  return out[0] ? 1 : 0;
}
