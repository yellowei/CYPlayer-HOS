/*
 * Task 2.4's playback loop — the first thing that runs the decode layer as a pipeline instead
 * of a test: open, software-decode (the emulator's only path — see the 2.3 memory), feed each
 * frame to the render layer, pace by pts, swap.  D4's hot path stays native end to end; nothing
 * crosses NAPI per frame (design line 11).
 *
 * Single instance for 2.4, documented: one playback, one renderer (xcomp's), one XComponent.
 * The multi-instance shape — one demux thread feeding N queues — is 2.8's, and the state machine
 * that formalizes start/stop/completed is 2.7's.  What 2.4 owns: the surface binding, the YUV
 * texture path, the three adaptation modes, and a demo that proves them on the emulator (the
 * probe said the emulator rasterizes for real — see the EGL memory).
 *
 * Lifecycle (the spec's first scenario, honored here): play before the surface is ready is legal
 * — the thread waits for the window and starts drawing when it arrives.  Surface destroyed
 * mid-run: drawing stops (the renderer reports no window); the full re-bind contract is D10's.
 *
 * Pacing: the first frame's pts anchors a CLOCK_MONOTONIC clock; each frame is drawn when its
 * pts comes due.  No audio yet (2.6) — the clock is the video's own.
 */
#ifndef CYPLAYER_PLAYBACK_H
#define CYPLAYER_PLAYBACK_H

#include <stddef.h>
#include <stdint.h>   /* the rgb sink's uint8_t pixels */

/* Start playing stream_index of url through the registered XComponent's surface, in mode
 * (render_gles.h's three).  Returns 0, or -1 with the reason in err.  Asynchronous: the call
 * returns as soon as the pipeline is up; the demo UI stays responsive. */
int playback_start(const char *url, int stream_index, int mode, char *err, size_t errlen);

/* Switch the adaptation mode during playback — the spec's "switchable mid-playback"; the next
 * frame uses it. */
void playback_set_mode(int mode);

/* The RGB fallback path (task 2.5, D4's "回退路径用 ArkUI Image + PixelMap"): a frame whose
 * format is not yuv420p is converted to RGBA (swscale) and handed to this sink — the UI layer
 * displays it.  The per-frame copy to the UI layer is the fallback's cost; the YUV main path is
 * the one that must not pay it (the spec's YUV requirement says exactly that).  The sink runs on
 * the playback thread and must not block long — the NAPI layer registers a threadsafe-function
 * sink here; the ArkTS side builds a PixelMap per frame.  The fallback event is logged once, the
 * first time a session takes this path.  NULL sink: fallback frames are logged and skipped. */
typedef void (*playback_rgb_sink_fn)(const uint8_t *rgba, int w, int h, int stride);
void playback_set_rgb_sink(playback_rgb_sink_fn fn);

/* Task 2.6: speed in [0.5, 2.0] — Sonic's speed/pitch pair on the audio path, pace division
 * on the video-only path (the spec's video-only rule).  Out-of-range values are ignored.
 * Safe to call during playback. */
void playback_set_speed(double speed);

/* The two clocks, microseconds — the sync measurement's primitives.  audio = what the
 * hardware is playing (GetTimestamp mapped through the speed — audio.h); video = pts of the
 * last frame handed to the screen.  -1 = not running / no such path. */
void playback_clocks(long long *audio_us, long long *video_us);

/* Stop, join, tear the pipeline down.  Idempotent when nothing is running. */
void playback_stop(void);

#endif /* CYPLAYER_PLAYBACK_H */
