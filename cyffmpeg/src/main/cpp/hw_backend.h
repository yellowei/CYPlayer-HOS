/*
 * hw_backend.h — the decode layer's hardware producer thread.
 *
 * This is glue, not a decoder: every OH_AVCodec call is made by libcyhwdecode.so, reached
 * through hw_bridge.h (dlopen).  What lives here is the part that belongs to this engine's
 * decode_stream() contract — walking the demuxer, converting packets to the hardware API,
 * and pushing the resulting records through the shared queue + window policy
 * (decode_internal.h), exactly like the software producer thread in decode.c.
 *
 * hw_backend_open runs the init check on the caller's thread before any thread exists: the
 * decoder must come up (create + start) and accept the stream's first video packet into an
 * app-addressable input buffer.  Any failure is an init failure; decode_stream() then runs
 * the software path and reports the fallback event once.  When the probe consumed the first
 * packet (step HW_STEP_BUFFERS) the caller rewinds the demuxer before the software run.
 */
#ifndef CYPLAYER_HW_BACKEND_H
#define CYPLAYER_HW_BACKEND_H

#include "decode_internal.h"
#include "demux.h"

struct hw_decoder;

/* The probe's answer: the decoder came up but refused the first packet (no app-addressable
 * input buffer, or the decoder rejected the stream).  The probe consumed that packet. */
#define HW_STEP_BUFFERS 5

/* Returns -1 on success (*out set, decoder started and first packet already fed), else the
 * step index that failed: 0 = create/start, 4 = start, 5 = buffer probe.  -2 = out of memory.
 * On any failure *out is NULL and nothing is left allocated. */
int hw_backend_open(struct hw_decoder **out, struct decode_queue *q, struct demux_source *src,
                    int stream_index);

/* Spawn the producer thread.  Returns 0, or -1 if the thread could not start — in which
 * case the backend is already freed and dq_eof has been signalled. */
int hw_backend_start(struct hw_decoder *d);

/* Did the decoder fail after open succeeded (bad profile, decoder error mid-run)?  Read it
 * AFTER the consumer loop and BEFORE hw_backend_join; decode_stream reruns the stream on
 * software when this is non-zero and reports the fallback event. */
int hw_backend_failed(struct hw_decoder *d);

/* Ask the producer to stop (the consumer reached its cap).  Idempotent with join. */
void hw_backend_stop(struct hw_decoder *d);

/* Wait for the producer (it signals dq_eof on its way out) and free the backend. */
void hw_backend_join(struct hw_decoder *d);

/* ---- synchronous playback client (playback.c's main path) -----------------------------
 * decode_stream()'s producer thread owns its own demuxer read loop; the playback loop already
 * owns the demuxer (seeks, audio routing, subtitles), so it drives the same libcyhwdecode
 * session directly: feed one converted packet, pull whatever frames are ready, draw them with
 * the loop's own pacing, and tell us when to flush.  No extra thread, no demuxer sharing. */

struct hw_play;
struct AVStream;
struct AVPacket;

/* One decoded frame.  The plane pointers point into the decoder's output buffer and stay
 * valid only until the NEXT hw_play_recv call (which returns that buffer to the decoder),
 * hw_play_flush or hw_play_close — a caller that needs the frame stable for redraws keeps its
 * own copy (playback.c's hw_last). */
struct hw_play_frame {
  int64_t pts_us;
  int width, height;
  int stride;          /* Y row stride in bytes */
  int chroma_stride;   /* UV (or U/V) row stride in bytes */
  int pix;             /* CYHW_PIXEL_NV12 / CYHW_PIXEL_NV21 / CYHW_PIXEL_YUV420P / OTHER */
  const uint8_t *y, *u, *v;
  int key;
};

/* Open the hardware decoder for `st` (H.264 / H.265 only).  Returns 0 on success (*out set),
 * -1 when the stream is unsupported or the package/decoder is unavailable — the caller then
 * stays on software.  Reads only the stream's codec parameters; no packet is consumed. */
int hw_play_open(struct hw_play **out, const struct AVStream *st);

/* Convert and feed one container packet (length-prefixed AVCC/HVCC or Annex-B).  0 = fed,
 * -1 = decoder failure or malformed packet (hw_play_failed() explains; caller falls back). */
int hw_play_send(struct hw_play *h, const struct AVPacket *pkt);

/* Pull the next decoded frame.  timeout_ms = 0 polls; > 0 waits for the EOS drain.
 *   1 = a frame was filled (valid until the next hw_play_recv / flush / close)
 *   0 = nothing ready yet
 *   2 = end of stream drained
 *  -1 = decoder failure (fall back to software) */
int hw_play_recv(struct hw_play *h, struct hw_play_frame *out, int timeout_ms);

/* Queue the end-of-stream marker (drain with hw_play_recv).  0 = accepted, -1 = failure. */
int hw_play_eos(struct hw_play *h);

/* Drop buffered input/output after a seek; the next keyframe carries the parameter sets
 * again.  0 = flushed, -1 = failure. */
int hw_play_flush(struct hw_play *h);

/* 1 = a decoder/platform error occurred (the caller must switch to software). */
int hw_play_failed(struct hw_play *h);

/* Release everything.  NULL is a no-op. */
void hw_play_close(struct hw_play *h);

/* 1 = this stream can be handed to the hardware decoder at all (codec + 8/10-bit 4:2:0-ish
 * container format), 0 = leave it on software.  Cheap; call before hw_play_open. */
int hw_play_eligible(const struct AVStream *st);

#endif /* CYPLAYER_HW_BACKEND_H */