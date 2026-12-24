/*
 * Task 2.6's audio pipeline — D5's single path: decoder -> swresample -> Sonic -> ring ->
 * OH_AudioRenderer.  PCM flows only inside native (design line 11); only control, state and
 * events cross the bridge.
 *
 * Threading, three parties, one lock (the Sonic mutex):
 *   - the playback/demux thread hands audio packets over (audio_push, ownership moves in);
 *   - the audio thread decodes, resamples, runs Sonic, fills the ring;
 *   - the audio framework's callback thread drains the ring into the buffer IT sized
 *     (the spike measured the callback asking for ~15.7 ms when told 20 — size every
 *     callback from the size it is given, never from the configured frame size).
 * Sonic lives on the audio thread; setSpeed takes the lock because the NAPI thread calls it.
 * The callback never touches Sonic — the ring is post-Sonic.
 *
 * The clock is the hardware truth: GetTimestamp's framePosition (the spike proved it
 * advances) mapped to media time through the speed, re-anchored on every speed change.
 * The video side paces against this clock when audio is present; video-only sources pace
 * on their own monotonic clock divided by speed (the spec's "no audio track adjusts video
 * pace only").
 *
 * Pause/resume/seek and volume are the state machine's and settings-api's (2.7) — this
 * layer gives them the primitives (start/stop/speed/clock) and nothing else.
 */
#ifndef CYPLAYER_AUDIO_H
#define CYPLAYER_AUDIO_H

#include <stddef.h>

struct AVPacket;          /* opaque here — the header stays free of libavcodec (same rule as demux.h) */
struct AVCodecParameters; /* ditto — and NOT an accident: the decoder needs the codecpar whole.
                             AAC's extradata (the AudioSpecificConfig) lives on it; open a decoder
                             from name+rate+channels alone and the decoder decodes nothing at all
                             (measured 2026-10-23: the clock never anchored, no SYNC line ever fired). */

struct audio;

/* Open the audio path for one stream.  `par` is the stream's codecpar — the decoder opens
 * from it (avcodec_parameters_to_context: extradata and all), and the renderer opens at the
 * stream's own rate/channels so the common case needs no resample (swresample covers the
 * rest).  tb_num/tb_den are the stream's timebase so pts arrives convertible to us.
 * Task 2.7 split: this CREATES (decoder, resampler, Sonic, renderer generated but not
 * started, thread not running); audio_start starts them.  The state machine's prepare must
 * be able to open without flowing (idle -> prepared), and pause must be able to stop the
 * flow without tearing down.  Returns NULL on failure with the reason in err. */
/* Task 4.1: `handle` is the playback instance this path belongs to — the loading edges
 * ('buffering'/'buffered') route through it on the shared bridge. */
struct audio *audio_open(const struct AVCodecParameters *par, int tb_num, int tb_den,
                         int handle,
                         char *err, size_t errlen);

/* Start the renderer and the thread (from audio_open's created state, and again after
 * audio_pause — ohaudio's Start doubles as resume from Paused). */
int audio_start(struct audio *a);

/* Pause: the framework stops calling the write callback, the ring fills, and the audio
 * thread parks on the ring's space condition — the producer pauses ITSELF through the
 * backpressure, no extra flag needed (that is the whole mechanism; the same lock, the same
 * cond, nothing new to race).  audio_resume starts the renderer again and the drain
 * resumes on its own. */
int audio_pause(struct audio *a);
int audio_resume(struct audio *a);

/* Hand one packet over — the queue CLONES it (the caller keeps ownership and unrefs as
 * usual; storing the caller's pointer instead is a race — the caller's next av_read_frame
 * refills the same object).  Called from the playback/demux thread.  Returns 0; -1 if the
 * queue is past its depth cap, meaning the caller should slow its read (back-pressure, the
 * same idea as 2.2's buffering window). */
int audio_push(struct audio *a, struct AVPacket *pkt);

/* The media-time clock, microseconds: what the hardware is playing right now.
 * -1 before the first sample has been fed (nothing to anchor to). */
long long audio_clock_us(struct audio *a);

/* Ring fill in microseconds at the native rate — what is queued AHEAD of the hardware right
 * now.  The ring is post-Sonic, so this is the honest "buffered ahead" the 3.1 panel's
 * progress bar shows (the spec says 含已缓冲段; this pipeline's video path reads per-frame
 * with no read-ahead queue, so on this path the ring IS the buffer).  Caller takes rlock. */
long long audio_buffered_us(struct audio *a);

/* Task 3.2's gesture verbs.  Volume [0,1] lands on the renderer's own SetVolume (the NDK call
 * exists — native_audiorenderer.h:341); the value is stored so a prepare-before-play instance
 * answers the gesture too, and start applies it once the renderer exists.  audio_flush is the
 * seek's producer-side flush: the queue, the ring and Sonic are the producer's and are flushed
 * here; the audio DECODER and the clock anchor belong to the audio thread, so that half is
 * REQUESTED (flush_req) and runs on the thread's own wake-up — the same ownership rule the
 * demuxer follows in playback.h. */
void audio_set_volume(struct audio *a, double vol);
void audio_flush(struct audio *a);

/* The renderer's actual volume (OH_AudioRenderer_GetVolume), [0,1]; -1 without a renderer.
 * A test hook's read-back — the default is 1.0 (audio_open), and a 0 here is silence. */
float audio_renderer_volume(struct audio *a);

/* Task 3.3's audio-track switch.  The DECODER is the audio thread's tool, so the switch is
 * REQUESTED and runs on the thread's own wake-up (the flush_req pattern, same ownership rule):
 * the caller — the PLAYBACK thread, which owns the demuxer and may read the stream's params —
 * clones `par`, stores the new stream's time_base, sets track_req, signals qcond.  The audio
 * thread then: drains the queue and resets the ring (the old track's packets and samples are
 * stale), re-opens its decoder on the clone, rebuilds swr per audio_open's rule when the new
 * decoder's format no longer matches, re-anchors on the first frame of the new track.
 *
 * The renderer's format is FIXED at audio_open (the first track's rate/channels — ohaudio's
 * ladder cannot re-shape a live renderer), so a switch is only honest between tracks that share
 * the format; the fixture (golden-audio2.mkv) does exactly that, and says so in its generator.
 * Best-effort mid-run: a failed re-open keeps the old decoder — a live switch never hard-fails
 * the session (the state machine's contract). */
void audio_select_track(struct audio *a, const struct AVCodecParameters *par,
                        int tb_num, int tb_den);

/* Speed in [0.5, 2.0] — Sonic's speed/pitch pair (speed = tempo, pitch = the compensation
 * multiplier that restores the original pitch: 2x is setSpeed(2)+setPitch(0.5), the README's
 * own pairing).  Re-anchors the clock so the mapping stays honest across the change.
 * Takes the Sonic lock — safe from the NAPI thread. */
int audio_set_speed(struct audio *a, double speed);

/* Drain: after the last packet, flush Sonic, let the ring run out, then stop the renderer.
 * Blocks until the hardware has played what it was given (bounded: the ring is two seconds). */
void audio_drain(struct audio *a);

/* Stop now (no drain) and free.  Idempotent. */
void audio_close(struct audio *a);

#endif /* CYPLAYER_AUDIO_H */
