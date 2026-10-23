/*
 * Task 2.6's spike — the question the audio pipeline stands on: can THIS device produce
 * sound at all?  The 2.4 probe proved the emulator rasterizes for real, but audio is a
 * different subsystem: a 2 GB emulator guest may have no audio policy or output device, and
 * if GenerateRenderer fails there, 2.6's verification (2x for 10 minutes, <100 ms drift,
 * measured automatically) needs a real device.
 *
 * So the probe walks the exact chain the audio layer will walk: builder -> sampling rate /
 * channels / format / encoding / frame size -> write-data callback -> usage -> generate ->
 * start -> two seconds of callbacks -> GetTimestamp -> underflow count -> stop -> release.
 * GetTimestamp is the primitive the sync measurement will rest on, and the underflow count
 * is the emulator's real-time answer — a renderer that underflows cannot hold a 100 ms
 * budget.  The callback fills a 440 Hz sine so a human with speakers can hear the answer.
 *
 * FIRST RUN, 2026-10-23, the emulator answers YES: every ladder step AUDIOSTREAM_SUCCESS,
 * generate ok (the output path exists), 127 callbacks in the 2 s window (the framework
 * pulls for real — it asked for ~15.7 ms chunks, not the 20 ms we set, so size every
 * callback from the size it is given, never from the configured frame size), GetTimestamp
 * advanced to frame_position 115872 (~2.4 s at 48 kHz — the 2 s window plus pipeline
 * latency), underflow 0.  So 2.6's verification runs on this emulator, and the audio clock
 * can rest on GetTimestamp.
 */
#ifndef CYPLAYER_AUDIOSPIKE_H
#define CYPLAYER_AUDIOSPIKE_H

#define AS_STR 64

struct audiospike_result {
  int builder_create;      /* each step is the AUDIOSTREAM_Result code it returned (0 = ok) */
  int set_sampling_rate;
  int set_channel_count;
  int set_sample_format;
  int set_encoding_type;
  int set_frame_size;
  int set_write_callback;
  int set_renderer_info;
  int generate_renderer;
  int start;
  int callbacks_seen;      /* how many times the audio framework asked us for data */
  long long frame_position;/* the hardware clock at sample time — the sync primitive */
  long long timestamp_ns;
  int underflow_count;     /* the real-time answer */
  int get_timestamp;       /* the GetTimestamp call itself */
  int stop;
  int release;
  char note[AS_STR];
};

/* Runs on the caller's thread and takes ~2 s (the start -> sample window). */
void audiospike_run(struct audiospike_result *r);

#endif /* CYPLAYER_AUDIOSPIKE_H */
