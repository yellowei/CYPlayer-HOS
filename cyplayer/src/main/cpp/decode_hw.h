/*
 * The OH_AVCodec backend's private interface — the hardware half of the decode layer (task 2.3,
 * design D6).  decode.c's dispatch owns it; nothing above the dispatch sees it.  The struct is
 * opaque here because its innards (the input handoff, the drain condvar, the framework's
 * callback bookkeeping) are this backend's business alone — the shared surface is the queue in
 * decode_internal.h, which is where the two backends meet.
 *
 * The ladder numbering matches hwprobe.h's (create, setcallback, configure, prepare, start —
 * the probe ran exactly this path and the emulator answered: AVC passes, HEVC fails at create).
 * hw_backend_open runs the ladder SYNCHRONOUSLY — every one of those five calls answers on the
 * spot — plus the first-buffer probe (feed one packet, ask the callback what its buffer's address
 * is, 3 s timeout; the emulator answers NULL for every buffer, measured 2026-10-23, so the data
 * path cannot run here).  The whole decision is made on the caller's thread before any thread
 * exists.  That is deliberate: the spec's 硬解初始化失败回退 is an INIT-time rule, and putting it
 * before the threads makes it impossible for the fallback to interrupt a run.
 */
#ifndef CYPLAYER_DECODE_HW_H
#define CYPLAYER_DECODE_HW_H

#include "decode_internal.h"
#include "demux.h"

struct hw_decoder;   /* the real thing lives in decode_hw.c */

/* hw_backend_open's step-5 answer (see its doc): the first-buffer probe ran and the buffers are
 * not app-addressable — and that means the probe consumed the stream's first packet asking the
 * question, so a fallback to software must rewind the demuxer before it starts. */
#define HW_STEP_BUFFERS 5

/* Run the ladder and the first-buffer probe.  Returns -1 if both passed (*out set, backend ready
 * to start), else the hwprobe step index that failed (0..4) or 5 for the probe's answer: the
 * buffers this device hands back are not app-addressable (or no buffer within 3 s) — an init
 * failure in the spec's sense.  OH_AVFormat_Create failing is not the framework answering — it is
 * us running out of memory — so it reports -2 and the caller treats it as a hard error, not a
 * fallback trigger.  On any return >= 0, *out is NULL and nothing is left allocated. */
int hw_backend_open(struct hw_decoder **out, struct decode_queue *q, struct demux_source *src,
                    int stream_index);

/* Spawn the producer thread (the packet feeder).  Returns 0, or -1 if the thread could not
 * start — in which case the backend is already freed and dq_eof has been signalled. */
int hw_backend_start(struct hw_decoder *d);

/* The consumer is done early (cap reached): wake every producer wait so it can tear the codec
 * down.  Idempotent with join — call stop, then join. */
void hw_backend_stop(struct hw_decoder *d);

/* Wait for the producer thread (it signals dq_eof on the way out) and free the backend. */
void hw_backend_join(struct hw_decoder *d);

#endif /* CYPLAYER_DECODE_HW_H */
