/*
 * The decode layer — task 2.2: a real decode thread, a frame queue, and the buffering window
 * the spec measures in SECONDS.  It sits on top of 2.1's demux layer (D1); ArkTS sees only
 * the NAPI surface in cyplayer_napi.c.
 *
 * WHAT THE SPEC ASKS FOR (player-core-ffmpeg, 动态缓冲窗口控制), and what this file is
 * therefore shaped by:
 *   - window min/max in SECONDS — not a byte budget.  The spec forbids a separate byte
 *     budget explicitly; the source project's "dynamic memory control" is this window plus
 *     the frame-rate cap plus decode concurrency, and those three are the whole mechanism.
 *   - max < min means 2 x min.
 *   - over the ceiling, SHRINK by dropping non-key data, and playback continues.
 *
 * THE POLICY AS IMPLEMENTED, stated exactly because "shrink the buffer" hides a decision:
 *   - the window is a ceiling on the DURATION queued, summed over the frames in the queue;
 *   - when it is exceeded, a NON-KEY incoming frame is dropped — that is the spec's lever,
 *     and it is the only one it names;
 *   - a KEY frame is never dropped.  It is kept, and it evicts non-key frames from the oldest
 *     end until the queue is back at or under the ceiling.  Dropping a key frame would orphan
 *     every frame behind it that was decoded against it.
 *   - when the oldest end is a key frame, eviction stops and the kept key frame stacks on top of
 *     the ceiling — so the window bounds what the policy may ACT on, not the queue's high-water
 *     mark.  Measured on device (2026-10-22): a 1.0 s window on golden.mp4's video stream peaks
 *     at 1.56 s, because the stream's first key frame sits at the head for the whole run and
 *     every later key frame adds 40 ms.  In the real player the playback clock drains the head
 *     and eviction resumes; here the consumer drains in batches, so the drift accumulates.
 *   - a window of 0/0 means no ceiling.  That is the baseline-matching run's setting, and only
 *     that: with no ceiling nothing is ever dropped, so the frame sequence is the decoder's own
 *     and can be compared to the reference tool's.
 *
 * WHAT MAKES THE WINDOW OBSERVABLE, because it is not the policy: the producer has to be able
 * to RUN AHEAD, and decode.c's consumer drains in batches (when the queue is full or the
 * producer is done) precisely so that it can.  A consumer woken on every push keeps the queue
 * near empty, the buffered duration never reaches the ceiling, and the shrink policy reports
 * zero forever.  In the real player the running-ahead is free — the consumer there is the
 * playback clock, and a clock is slow by construction.
 *
 * And what the LOWER BOUND is for, stated because the spec asks for a min and a max and the
 * difference between them has to live somewhere: in this file the min feeds the max < min rule
 * and nothing else.  Its other job — "accumulate this much before playback starts", which is
 * what the spec's 弱网 scenario means — needs a playback clock to be enforced against, and this
 * layer does not have one yet.  That belongs with 2.6 (audio clock) and 2.8 (the concurrency
 * model), and saying so here is cheaper than discovering it as a silent gap.
 *
 * A MEASURED CONSEQUENCE, and the reason the shrink test runs on video: **every AAC audio
 * frame is a key frame.**  Counted 2026-10-22 over the golden baseline — 0 non-key frames out
 * of 100 on all six audio streams, 91 non-key out of 100 on every video stream.  So on an
 * audio stream the policy has nothing it is allowed to drop, and the queue falls back to
 * blocking backpressure at its capacity.  That is a fact about AAC (no inter-frame dependency,
 * so every frame stands alone), not a limitation of this code — but it means "the window
 * shrinks" is only observable on video, and a test that asserted it on audio would be
 * asserting a thing the spec's own lever cannot do.
 *
 * The queue holds fixed-size RECORDS — the metadata the baseline carries, plus the audio
 * checksum — not AVFrames.  That is what keeps the path under test allocation-free (the same
 * rule demux.h states for the probe), and it is why the capacity below is a capacity and not
 * a byte budget in disguise: 128 records is a bound on the queue, the window is a bound on
 * the buffering, and neither is a memory target.
 *
 * THE HARDWARE PATH (task 2.3, design D6) shares this struct and this queue, and reports a
 * SUBSET per frame — which is the contract the 2.3 test compares on, and the reason it does not
 * compare the rest.  Verified against the installed SDK headers (2026-10-23), full table in
 * decode_hw.c's header: pts, key, width, height are honest on both paths; pix_fmt is each path's
 * own (they differ by construction); duration and pict_type are hardware blind spots.  The
 * switch (use_hw below) applies to h264 and h265 sources only — D6 names exactly those two —
 * and default software is the spec's own default, not a preference.
 *
 * ONE THREAD PER CALL, decoding ONE STREAM.  A running player wants one demux thread feeding
 * N per-stream queues (av_read_frame is per-AVFormatContext, so N threads cannot each call it
 * on the same context and be safe), and that fan-out is 2.8's concurrency model — it is named
 * here so nobody reads this file as the final architecture.
 *
 * The audio checksum is MD5 over the frame's samples converted to s16, which is what makes it
 * comparable to `framemd5` on the reference side; that the two agree is measured, in
 * third_party/build/check-md5.sh.  Video gets no checksum here at all — FFmpeg's IDCT/asm
 * implementations are not bit-exact with each other, so a video checksum would pass today and
 * break on the arm64 target where NEON is on.  Pixel correctness is 2.4's.
 */
#ifndef CYPLAYER_DECODE_H
#define CYPLAYER_DECODE_H

#include <stddef.h>

#include "demux.h"   /* struct demux_source — the decode layer opens sources through it */

/* Queue capacity, in frames.  A capacity, not a byte budget — see the header.  It has to be
 * comfortably above what the smallest testable window holds (1.0 s of video is 25 frames at
 * 25 fps, 1.0 s of audio is 43 at 44.1 kHz) or the queue would hit capacity before it ever
 * hit the window, and the test would be measuring the capacity. */
#define DECODE_QUEUE_MAX 128

/* What task 2.2's verification asks for — "decode the first 100 frames and match the
 * baseline" — and the size of the record array below, so `cap` cannot exceed it. */
#define DECODE_CAP 100

/* 32 hex chars + NUL.  av_md5_final writes 16 raw bytes (av_md5_size, read off md5.h); the
 * hex form is what the baseline file carries, so the comparison is string-to-string. */
#define DECODE_MD5_HEX 33

/* One decoded frame, in DECODE order — the order the decoder emits, which is what both sides
 * produce.  Field names are the baseline's (tests/golden/expected_frames.json), and the
 * baseline drops any field the reference tool did not report, so a field missing from a
 * baseline record is not asserted.  That is what keeps this struct from having to invent
 * values: ffprobe's audio frame record carries no sample_rate at all, and the AAC priming
 * frame carries no duration. */
struct decode_frame {
  long long pts_us;              /* AV_NOPTS_VALUE in, DECODE_NO_PTS out */
  long long duration_us;         /* 0 when the frame carries none — the priming frame does */
  int key;                       /* 1 = key frame; the policy may only drop the others */
  char pix_fmt[32];              /* video */
  char pict_type[8];             /* one char from av_get_picture_type_char, as a string */
  int width, height;             /* video */
  char sample_fmt[32];           /* audio */
  int sample_rate;               /* audio — the FRAME's own field, which the decoder leaves
                                   unset on these files (measured: ffprobe reports no
                                   sample_rate per audio frame, so the baseline does not carry
                                   it and nothing here asserts it).  The swr setup uses the
                                   codec context's real rate; that is a config input, not this
                                   field, and keeping the two apart is the point. */
  int channels;                  /* audio */
  char channel_layout[32];       /* audio */
  int nb_samples;                /* audio */
  char checksum[DECODE_MD5_HEX]; /* audio only, empty for video — the name is the baseline's */
};

/* A frame whose pts the decoder did not know.  -1 because 0 is a real pts here — the golden
 * files' first frame of every stream sits at 0. */
#define DECODE_NO_PTS (-1LL)

struct decode_stats {
  long long window_min_us;      /* the start threshold, as configured (the rule never moves it) */
  long long window_max_us;      /* the EFFECTIVE ceiling, after the max < min rule */
  long long peak_buffered_us;   /* high-water mark of queued duration, over the whole run */
  long long dropped_nonkey;     /* frames the policy dropped — the shrink the spec asks for */
  int shrank;                   /* 1 if the policy ever fired at all */
  int fell_back;                /* task 2.3's 回退 event, reported once per run: 1 if hardware
                                   was asked for, the codec WAS h264/h265 (the switch only
                                   applies to those two — on anything else it is a no-op, and a
                                   no-op is not an event), and the hardware init failed.  The
                                   run CONTINUES on the software path — the spec's 不中断播放.
                                   The full event bridge to ArkTS is 2.7; this field is the
                                   observable until then. */
};

struct decode_result {
  struct decode_frame frames[DECODE_CAP];
  unsigned int nb_frames;
  struct decode_stats stats;
};

/* ~20 KB, so callers on small stacks should heap-allocate it rather than declare one.
 *
 * use_hw: 0 = software (the spec's default), 1 = ask for the OH_AVCodec hardware path — which
 * applies to h264/h265 sources only (D6's two names).  On those, an init failure falls back to
 * software for this run and reports it via stats.fell_back; on any other codec the request is a
 * no-op and no event fires.  The queue, the window policy and the consumer are shared between
 * the two paths — decode_internal.h is where they live so they cannot drift. */
int decode_stream(const char *url, int stream_index, double window_min_s, double window_max_s,
                  unsigned int cap, int use_hw, struct decode_result *out, char *err,
                  size_t errlen);

#endif /* CYPLAYER_DECODE_H */
