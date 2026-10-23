/*
 * The shared queue + window policy — the heart of the decode layer, used by BOTH backends:
 * software in decode.c, OH_AVCodec in decode_hw.c.  The window is a property of the PIPELINE,
 * not of the decoder (the spec's 动态缓冲窗口控制 sits above the choice of decoder), so the
 * policy runs once, here, and both backends push through it.  decode.h states the policy; this
 * file is where it lives so the two backends cannot drift from each other.
 *
 * The queue holds the same fixed-size records as decode.h — the path stays allocation-free (the
 * same rule demux.h states for the probe).  Locking: one mutex over the queue only; each backend
 * keeps its own FFmpeg/NDK state private and touches the queue only through dq_push.
 *
 * The consumer's batch-drain rule (decode.h: the producer must be able to RUN AHEAD) lives in
 * decode_stream() and is shared too — both backends feed the same consumer loop.
 */
#ifndef CYPLAYER_DECODE_INTERNAL_H
#define CYPLAYER_DECODE_INTERNAL_H

#include <stddef.h>
#include <pthread.h>

#include "decode.h"

struct decode_queue {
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
  pthread_cond_t cv_data;       /* consumer waits here when nothing is queued */
  pthread_cond_t cv_space;      /* producer waits here at capacity */
};

void dq_init(struct decode_queue *q, long long window_min_us, long long window_max_us);
void dq_destroy(struct decode_queue *q);

/* Queue one record, applying the window policy on the way in.  Returns 1 if it was queued,
 * 0 if the policy dropped it.  This is decode.h's policy, verbatim — the two backends call the
 * same function so "the window shrinks" means one thing across both. */
int dq_push(struct decode_queue *q, const struct decode_frame *rec);

/* Signal that the producer is done (sets eof under the mutex, wakes the consumer). */
void dq_eof(struct decode_queue *q);

#endif /* CYPLAYER_DECODE_INTERNAL_H */
