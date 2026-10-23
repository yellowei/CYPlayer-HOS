/*
 * Task 2.6's spike — see audiospike.h for the question.  The answer lands in the header
 * comment on first run, same as the 2.3/2.4 probes.
 */
#include "audiospike.h"

#include <math.h>
#include <stdio.h>
#include <time.h>

#include <ohaudio/native_audiostreambuilder.h>
#include <ohaudio/native_audiorenderer.h>
#include <ohaudio/native_audiostream_base.h>

/* Callback state — the audio framework calls back on ITS thread.  Single instance, like
 * playback's g_pb: this is a spike, not a pool. */
static volatile int g_cb_seen;
static long long g_phase;   /* samples elapsed, for the 440 Hz sine */

#define SPIKE_RATE 48000
#define SPIKE_CH 2
#define SPIKE_FRAME_BYTES (SPIKE_CH * 2)   /* S16LE interleaved */
#define SPIKE_PI 3.14159265358979   /* musl hides M_PI without _GNU_SOURCE */

static OH_AudioData_Callback_Result on_write(OH_AudioRenderer *renderer, void *user_data,
                                             void *audio_data, int32_t audio_data_size) {
  (void)renderer; (void)user_data;
  short *s = (short *)audio_data;
  int frames = (int)(audio_data_size / SPIKE_FRAME_BYTES);
  g_cb_seen++;
  for (int i = 0; i < frames; i++) {
    double t = (double)(g_phase + i) / SPIKE_RATE;
    short v = (short)(8000.0 * sin(2.0 * SPIKE_PI * 440.0 * t));   /* both channels the same */
    s[i * SPIKE_CH + 0] = v;
    s[i * SPIKE_CH + 1] = v;
  }
  g_phase += frames;
  return AUDIO_DATA_CALLBACK_RESULT_VALID;
}

void audiospike_run(struct audiospike_result *r) {
  OH_AudioStreamBuilder *b = NULL;
  OH_AudioRenderer *ar = NULL;

  r->builder_create = OH_AudioStreamBuilder_Create(&b, AUDIOSTREAM_TYPE_RENDERER);
  if (r->builder_create != AUDIOSTREAM_SUCCESS) {
    snprintf(r->note, AS_STR, "builder create failed — nothing below can run");
    return;
  }
  r->set_sampling_rate = OH_AudioStreamBuilder_SetSamplingRate(b, SPIKE_RATE);
  r->set_channel_count = OH_AudioStreamBuilder_SetChannelCount(b, SPIKE_CH);
  r->set_sample_format = OH_AudioStreamBuilder_SetSampleFormat(b, AUDIOSTREAM_SAMPLE_S16LE);
  r->set_encoding_type = OH_AudioStreamBuilder_SetEncodingType(b, AUDIOSTREAM_ENCODING_TYPE_RAW);
  r->set_frame_size = OH_AudioStreamBuilder_SetFrameSizeInCallback(b, 960);  /* 20 ms */
  r->set_write_callback = OH_AudioStreamBuilder_SetRendererWriteDataCallback(b, on_write, NULL);
  r->set_renderer_info = OH_AudioStreamBuilder_SetRendererInfo(b, AUDIOSTREAM_USAGE_MUSIC);

  r->generate_renderer = OH_AudioStreamBuilder_GenerateRenderer(b, &ar);
  OH_AudioStreamBuilder_Destroy(b);
  if (r->generate_renderer != AUDIOSTREAM_SUCCESS) {
    snprintf(r->note, AS_STR, "generate failed — no output path on this device");
    return;
  }

  g_cb_seen = 0;
  g_phase = 0;
  r->start = OH_AudioRenderer_Start(ar);
  if (r->start == AUDIOSTREAM_SUCCESS) {
    struct timespec ts = { 2, 0 };
    nanosleep(&ts, NULL);   /* the start -> sample window the header promises */
    r->callbacks_seen = g_cb_seen;
    r->get_timestamp = OH_AudioRenderer_GetTimestamp(ar, CLOCK_MONOTONIC,
                                                     &r->frame_position, &r->timestamp_ns);
    uint32_t uc = 0;
    OH_AudioRenderer_GetUnderflowCount(ar, &uc);
    r->underflow_count = (int)uc;
    r->stop = OH_AudioRenderer_Stop(ar);
  }
  r->release = OH_AudioRenderer_Release(ar);

  snprintf(r->note, AS_STR, "%d callbacks in 2 s", r->callbacks_seen);
}
