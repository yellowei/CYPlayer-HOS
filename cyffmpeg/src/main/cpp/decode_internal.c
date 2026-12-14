/*
 * The shared queue + window policy, implemented — see decode_internal.h for why it is shared
 * (the window is a pipeline property, so the policy must run once, not once per backend).  The
 * policy text lives in decode.h; this file is that text as code, moved verbatim from decode.c
 * when the second backend arrived — which is the point: the two backends cannot drift from each
 * other because there is only one push().
 *
 * Locking: the queue's own mutex, held for the whole policy decision.  Backends call dq_push
 * and nothing else on the hot path; dq_push may BLOCK at capacity (the producer must be able to
 * run ahead — decode.h), so callers must be threads, not callbacks that cannot sleep.  The
 * hardware backend's output callback is such a thread (the media framework's own), which is why
 * this is safe there.
 */
#include "decode_internal.h"

#include <stdio.h>
#include <string.h>
#include <pthread.h>

void dq_init(struct decode_queue *q, long long window_min_us, long long window_max_us) {
  memset(q, 0, sizeof *q);
  q->window_min_us = window_min_us;
  q->window_max_us = window_max_us;   /* the EFFECTIVE ceiling — the max<min rule ran before
                                         this call, in decode_stream (it is the spec's rule) */
  pthread_mutex_init(&q->m, NULL);
  pthread_cond_init(&q->cv_data, NULL);
  pthread_cond_init(&q->cv_space, NULL);
}

void dq_destroy(struct decode_queue *q) {
  pthread_cond_destroy(&q->cv_data);
  pthread_cond_destroy(&q->cv_space);
  pthread_mutex_destroy(&q->m);
}

int dq_push(struct decode_queue *q, const struct decode_frame *rec) {
  int dropped = 0;

  pthread_mutex_lock(&q->m);
  if (!q->stop && q->window_max_us > 0 &&
      q->buffered_us + rec->duration_us > q->window_max_us) {
    q->shrank = 1;                       /* the policy fired — the observable half of 2.2 */
    if (!rec->key) {
      q->dropped_nonkey++;               /* the spec's lever: drop non-key data */
      dropped = 1;
    } else {
      /* A key frame is kept and evicts from the oldest end.  A key frame at the head stops the
       * shrink — dropping it would orphan every frame behind it that was decoded against it.
       * (The consequence — the queue can sit above the ceiling — is measured and documented in
       * decode.h; it applies to both backends for the same reason.) */
      while (q->count > 0 && q->buffered_us + rec->duration_us > q->window_max_us) {
        if (q->slot[q->head].key)
          break;
        q->buffered_us -= q->slot[q->head].duration_us;
        q->head = (q->head + 1) % DECODE_QUEUE_MAX;
        q->count--;
        q->dropped_nonkey++;
      }
    }
  }

  if (!dropped && !q->stop) {
    while (q->count == DECODE_QUEUE_MAX && !q->stop)
      pthread_cond_wait(&q->cv_space, &q->m);   /* capacity, not a byte budget */
    if (!q->stop) {
      int tail = (q->head + q->count) % DECODE_QUEUE_MAX;

      q->slot[tail] = *rec;
      q->count++;
      q->buffered_us += rec->duration_us;
      if (q->buffered_us > q->peak_buffered_us)
        q->peak_buffered_us = q->buffered_us;
      pthread_cond_signal(&q->cv_data);
    }
  }
  pthread_mutex_unlock(&q->m);
  return !dropped;
}

void dq_eof(struct decode_queue *q) {
  pthread_mutex_lock(&q->m);
  q->eof = 1;
  pthread_cond_signal(&q->cv_data);
  pthread_mutex_unlock(&q->m);
}
