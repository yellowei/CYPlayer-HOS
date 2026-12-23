/*
 * fix-4k-hevc-playback D1 — the ONE video software-decode thread policy, shared by both
 * video open sites: playback.c's prepare_core (the playback pipeline) and decode.c's
 * decode_stream (the decode-stream path).  They call the same helper so the two paths
 * cannot drift from each other.
 *
 * The measured fact this file exists for (2026-12-22, design.md Context): FFmpeg 7.1.5's
 * AVCodecContext.thread_count DEFAULTS TO 1 — not auto.  A 4K60 HEVC Main ~26 Mbps source
 * decodes at ~0.6x realtime on one thread; the pace() budget then drops every frame forever
 * while the state stays "playing".  Host trend on a 20 s slice: 1 thr 36 fps, 2 -> 67,
 * 4 -> 108, 8 -> 170, auto -> 231.
 *
 * The policy: for VIDEO decoders that advertise AV_CODEC_CAP_FRAME_THREADS,
 *   thread_count = clamp(av_cpu_count(), 1, 4);  thread_type = FF_THREAD_FRAME (explicit —
 *   leaving slice selection implicit is how the two sites used to differ in spirit).
 * The cap is 4, not auto: a 4K frame-thread context holds several full-size frames PER
 * thread; 14 cores on the phone / 32 on the host would multiply memory for little gain
 * beyond 4 (4 threads already clear 60 fps with headroom).  Audio decoders and codecs
 * without frame threading are left exactly as they were — the helper is a no-op on them.
 *
 * The log line is the evidence: "video decode: threads=N cpu=C WxH" at decoder open, same
 * domain/tag as playback.c so both entry points read identically in hilog.
 */
#ifndef CYPLAYER_VIDEO_THREADS_H
#define CYPLAYER_VIDEO_THREADS_H

#include <libavcodec/avcodec.h>
#include <libavcodec/codec.h>      /* AVCodec.capabilities, AV_CODEC_CAP_FRAME_THREADS */
#include <libavutil/cpu.h>         /* av_cpu_count */

#include <hilog/log.h>

/* Test-only cap override (fix-4k-hevc-playback D3 / task 3.2): 0 = the policy default.
 * DEFINED in playback.c, set through the NAPI hook setVideoThreadLimitForTest BEFORE an
 * open (thread_count is an open-time option).  Not a public tuning knob — the public HAR
 * surface does not export it; the .d.ts marks it test-only like setForceFallback. */
extern int g_video_threads_test_cap;

/* Call after avcodec_parameters_to_context, BEFORE avcodec_open2 — thread_count/type are
 * open-time options.  No-op for audio and for decoders without frame threading. */
static inline void video_threads_apply(AVCodecContext *ctx, const AVCodec *codec) {
  int cpu, n;

  if (!ctx || !codec)
    return;
  if (ctx->codec_type != AVMEDIA_TYPE_VIDEO)
    return;
  if (!(codec->capabilities & AV_CODEC_CAP_FRAME_THREADS))
    return;

  cpu = av_cpu_count();
  n = cpu < 1 ? 1 : (cpu > 4 ? 4 : cpu);
  if (g_video_threads_test_cap > 0 && n > g_video_threads_test_cap)
    n = g_video_threads_test_cap;
  ctx->thread_count = n;
  ctx->thread_type = FF_THREAD_FRAME;

  /* %{public}d only — hilog masks non-public args, and %{public}lld prints literally
   * on this system (CLAUDE.md's instrument facts). */
  OH_LOG_Print(LOG_APP, LOG_INFO, 0xC123, "cyplayer",
               "video decode: threads=%{public}d cpu=%{public}d %{public}dx%{public}d",
               n, cpu, ctx->width, ctx->height);
}

#endif /* CYPLAYER_VIDEO_THREADS_H */