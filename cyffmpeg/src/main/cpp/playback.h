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
 *
 * Video decode threading (fix-4k-hevc-playback D1): FFmpeg 7.1.5's AVCodecContext.thread_count
 * DEFAULTS TO 1 — not auto.  prepare_core applies the shared policy in video_threads.h before
 * avcodec_open2: frame-thread-capable VIDEO decoders get thread_count = clamp(av_cpu_count(),
 * 1, 4), thread_type = FF_THREAD_FRAME.  The cap is 4, not auto, because a 4K frame-thread
 * context holds several full-size frames PER thread (14 cores on the phone would multiply
 * memory for little gain — 4 threads already clear 4K60).  decode.c's decode_stream calls the
 * same helper; the open log "video decode: threads=N cpu=C WxH" is the evidence.
 */
#ifndef CYPLAYER_PLAYBACK_H
#define CYPLAYER_PLAYBACK_H

#include <stddef.h>
#include <stdint.h>   /* the rgb sink's uint8_t pixels */

/* Task 2.7's lifecycle — the state machine's primitives (D9: the machine itself lives in
 * ArkTS; native opens, starts, pauses, stops, and reports).  The split:
 *   prepare  open demux + decoders + audio path, NOTHING flows (the idle -> prepared edge)
 *   play     start the flow (prepared -> playing; also the paused -> playing resume)
 *   pause    pacing flag + renderer pause (audio.h's backpressure-parks-the-producer note)
 *   stop     join, tear down, free — the instance is idle again, ready to prepare anew
 * The spec's "instance can be reset and used again" is stop-then-prepare; native holds no
 * stopped-but-retained state.  Single instance until 2.8's multi-instance shape (the header
 * note at the top of this file). */
/* Task 5.3: mo carries credentials and protocol switches that must not live in the URL
 * (NULL = the old behaviour, URL userinfo only).  Every entry point keeps the extra argument
 * at the same position so a caller cannot silently pass credentials to the wrong slot. */
struct demux_media_options;
int playback_prepare(const char *url, int stream_index,
                     const struct demux_media_options *mo, char *err, size_t errlen);
int playback_play(char *err, size_t errlen);
void playback_pause(void);
void playback_resume(void);

/* Events to ArkTS (D7: NAPI callbacks go through a threadsafe function).  Called from the
 * playback thread — the sink must not block long.  "completed" fires once at EOF after the
 * drain; the error edge is synchronous (prepare/play return -1 with the reason) because the
 * caller asked for it and can carry it right there. */
/* Task 3.6 grew the payload: subtitle events carry their display window (absolute media-time
 * µs — the house unit) because the display needs to know when to unshow; the older events
 * pass 0/0.  The .d.ts's PlayerEvent mirrors the two fields. */
/* Task 4.1 (D10): the instance registry — the player instance lives independently of any
 * surface.  Handles are 1-based; 0 means "the legacy default instance" (the first one the
 * legacy entry points created), so every pre-4.1 call shape and test stays untouched.  The
 * registry cap is provisional until 4.4 measures the real ceiling. */
#define PLAYBACK_MAX_INSTANCES 8
int  playback_create(void);                 /* 0 when the registry is full */
void playback_destroy(int handle);          /* the instance is gone; its settings go with it */

/* bind/unbind — D10's contract (specs/list-playback 回收与恢复).  bind attaches a renderer to
 * the named XComponent surface (the surface must be live — ArkUI created it); unbind releases
 * the render context and the surface reference.  The survival boundary (the spec's words):
 * position/speed/volume/tracks stay on the instance; surface/context/buffers do not — they
 * rebuild on re-bind. */
int  playback_bind(int handle, const char *surface_id, int w, int h, char *err, size_t errlen);
void playback_unbind(int handle);
/* Surface resize (fullscreen / rotation / window resize, 2026-12-22): the XComponent's pixel
 * size changed while bound — the renderer refits its viewport and aspect math.  handle 0 = the
 * legacy default renderer.  Returns 0, or -1 when nothing is attached for the handle. */
int  playback_resize(int handle, int w, int h);

/* The lifecycle, per instance (the legacy entry points below delegate here with the default
 * handle).  reset is the ArkTS machine's own edge (native holds no stopped-but-retained state),
 * so there is no reset_h. */
int  playback_prepare_h(int handle, const char *url, int stream_index,
                        const struct demux_media_options *mo, char *err, size_t errlen);

/* Task 6.3b: the same open, off the caller's thread.  Returns 0 once the work is started (the
 * open then reports through the event bridge: "prepared" or "error" with the reason, both
 * carrying this handle), or -1 with a reason immediately when it cannot start (no such
 * instance, an open already in flight, nothing left to cancel).  The synchronous prepare above
 * stays: the tests and the CLI-shaped callers want the answer at the call site.
 *
 * Thread rules while an open is in flight: play/pause/resume/seek/volume/track verbs are
 * refused or ignored (there is no stream yet); stop()/unbind() only SET THE CANCEL and return —
 * the opening thread performs the teardown and answers the terminal event, so nothing races
 * avformat.  destroy() is refused until the event has been delivered. */
int  playback_prepare_async(int handle, const char *url, int stream_index,
                            const struct demux_media_options *mo, char *err, size_t errlen);
void playback_cancel_prepare(int handle);
int  playback_is_preparing(int handle);
int  playback_play_h(int handle, char *err, size_t errlen);
void playback_pause_h(int handle);
void playback_resume_h(int handle);
void playback_stop_h(int handle);
/* The survival-boundary verbs, per instance — these values SURVIVE unbind (the spec's list). */
void playback_set_speed_h(int handle, double speed);
void playback_set_volume_h(int handle, double vol);
void playback_seek_h(int handle, long long target_us);
void playback_select_audio_track_h(int handle, int stream_index);
void playback_select_subtitle_track_h(int handle, int stream_index);
void playback_status_h(int handle, long long *position_us, long long *buffered_us,
                       long long *duration_us);   /* the survival test reads it per instance */
/* Task 4.4: the per-instance sync counters (the spec's 无静默丢帧 criterion — drops must be
 * observable).  The loop thread writes; JS reads (the house volatile pattern, benign). */
void playback_counters_h(int handle, long long *drawn, long long *dropped);

/* The event payload grew `instance` (task 4.1) — the bridge is one JS callback for the whole
 * process (D7); the ArkTS side routes by this field.  0 = the legacy default instance. */
typedef void (*playback_event_fn)(const char *event, int code, const char *msg,
                                  long long start_us, long long end_us, int instance);
void playback_set_event_cb(playback_event_fn fn);

/* Task 3.5: emit an event on the same bridge from anywhere in the native side — the ui-layer
 * 加载与提示 edges ('buffering' when the audio ring runs dry, 'buffered' when it refills;
 * audio.c runs them from the audio framework's thread, which is exactly the thread the sink
 * was built for — D7's tsfn).  Task 3.6's 'subtitle'/'subtitle-clear' ride it too (the
 * playback thread — the loop is the demuxer's owner).  No-op until the bridge is set. */
void playback_emit_event(const char *event, int code, const char *msg,
                         long long start_us, long long end_us, int instance);

/* Task 3.6: the subtitle track switch — the track_req pattern (JS sets, the loop performs;
 * -1 is the loop's own 'no request' sentinel, so OFF is -2).  The loop opens the decoder for
 * the stream, routes its packets, and fires 'subtitle-clear' so the display drops what it
 * shows — the spec's 字幕立即来自新轨. */
void playback_select_subtitle_track(int stream_index);

/* Start playing stream_index of url through the registered XComponent's surface, in mode
 * (render_gles.h's three).  Returns 0, or -1 with the reason in err.  Asynchronous: the call
 * returns as soon as the pipeline is up; the demo UI stays responsive.  2.4's original entry,
 * kept as prepare+play for the demo and the existing tests. */
int playback_start(const char *url, int stream_index, int mode, char *err, size_t errlen);

/* Switch the adaptation mode during playback — the spec's "switchable mid-playback"; the next
 * frame uses it. */
void playback_set_mode(int mode);

/* Task 4.4 (D-ux7): the per-instance mode verb.  Mode used to be reachable only through the
 * owner's legacy verb (xcomp's slot-0 renderer); a registry instance now carries its OWN mode —
 * the field is the instance's (it survives unbind, the same survival list as speed/volume), the
 * verb applies it to the instance's renderer (falling back to the default slot for the pre-bind
 * edge — the same shape as playback_set_render_flip), and bind re-applies the field onto the
 * renderer it creates.  modeH answers the instance's current mode (-1 = no such instance) — the
 * host reads it (the demo's aspect entry marks the current selection with it). */
void playback_set_mode_h(int handle, int mode);
int  playback_mode_h(int handle);

/* The RGB fallback path (task 2.5, D4's "回退路径用 ArkUI Image + PixelMap"): a frame whose
 * format is not yuv420p is converted to RGBA (swscale) and handed to this sink — the UI layer
 * displays it.  The per-frame copy to the UI layer is the fallback's cost; the YUV main path is
 * the one that must not pay it (the spec's YUV requirement says exactly that).  The sink runs on
 * the playback thread and must not block long — the NAPI layer registers a threadsafe-function
 * sink here; the ArkTS side builds a PixelMap per frame.  The fallback event is logged once, the
 * first time a session takes this path.  NULL sink: fallback frames are logged and skipped. */
/* Task 4.1 grew `instance` (the same routing field as the event bridge — 0 = the legacy
 * default instance); the demo's callback lambda takes the extra param. */
typedef void (*playback_rgb_sink_fn)(const uint8_t *rgba, int w, int h, int stride, int instance);
void playback_set_rgb_sink(playback_rgb_sink_fn fn);

/* Task 5.5 (spec render-pipeline 截图): the current frame as image data, both render paths
 * answering (the spec's 两种渲染路径下结果一致).  The GL path: the loop thread answers a
 * shot_req with a glReadPixels of the back buffer right after the draw — the frame about to
 * be displayed (the request pattern, this header's thread rules; the readback itself is
 * render_gles.h's).  The RGB fallback path: the last frame the sink delivered — the NAPI
 * layer keeps it (the sink's buffer is freed when the sink returns, so the NAPI side copied
 * it; the last copy IS the displayed frame on that path).  The NAPI verb answers whichever
 * path is live; on this emulator both are reachable (the golden is yuv420p — the GL path;
 * a non-yuv420p source takes the fallback).  *out is malloc'd RGBA, caller frees. */
int playback_screenshot(int handle, unsigned char **out, unsigned int *w, unsigned int *h,
                        char *err, size_t errlen);
/* Which path is displaying this instance's frames: 1 = the RGB fallback took a frame this
 * session, 0 = the YUV/GL path (or nothing played yet).  The screenshot verb asks, so the
 * live path answers (the spec's 一致 is the two paths answering the SAME frame — the test
 * drives one path at a time). */
int playback_fallback_active(int handle);
/* Task 6.2 TEST HOOK (not a public API — the spec promises the fallback on frame FORMAT, not a
 * force switch): route even yuv420p through the RGB fallback, so one fixture can be answered by
 * BOTH render paths and the spec's 两种渲染路径下结果一致 is checked directly on one frame.
 * The Screenshot test's device branch uses it; the JS bridge's setForceFallback mirrors it. */
void playback_set_force_fallback(int handle, int on);

/* fix-4k-hevc-playback D3: sustained-lag degradation as observability.  The playback loop
 * enters when frames stay late past DEGRADE_AFTER_US (1 s) with >= DEGRADE_MIN_DROPS (12)
 * drops: skip_frame = AVDISCARD_NONREF + skip_loop_filter = AVDISCARD_ALL (the ONE level —
 * the former BIDIR escalation broke HEVC hierarchical-B reference chains and was removed
 * 2026-12-23), event "degraded"; a quiet on-time run (RECOVER_AFTER_US 1 s, >=
 * RECOVER_MIN_DRAWN 8 draws) restores both defaults and emits "recovered"; a successful seek
 * clears them too and emits "recovered".  D3 supplement (2026-12-24): when sustained lag
 * outlives the skip (still late 1 s / 12 drops while degraded, or the stream has no
 * reference-independent pictures at all — the LG 4K60 demo is 100 % reference slices), the
 * loop jumps forward to the next clean keyframe at/after the clock and restarts video AND
 * audio there (lag resync; log "decode resync: ..."), so frames_drawn keeps advancing
 * instead of freezing.  playback_degraded answers the level (0/1);
 * the counters remain the machine-readable evidence.  No public tuning knob. */
int playback_degraded(int handle);
/* 1 = the instance's video frames come from the hardware decoder (libcyhwdecode via dlopen),
 * 0 = software.  Read-only; the device tests poll it to prove the main path took hardware. */
int playback_hw_active(int handle);
/* The hardware-decode PREFERENCE (the settings-api hardwareDecode switch, D6).  on=1 asks for
 * the hardware main path (the shipped default: eligible H.264/H.265 4:2:0 streams take
 * libcyhwdecode, everything else stays on software); on=0 forces software even for eligible
 * streams.  This is a PREPARE-TIME decision: the hardware session is created in prepare_core,
 * so a change lands on the NEXT prepare (the demo re-opens the source to apply it).  The
 * preference survives stop->prepare on a registry instance; the legacy default (handle 0) is
 * re-allocated per open, so a file-scope pending value carries it across that re-alloc, the
 * same shape playback_set_render_flip uses.  Default 1. */
void playback_set_hw_decode(int handle, int on);
/* 3.2 TEST HOOK (not public API — the setForceFallback precedent): cap the NEXT video open's
 * frame threads so the degraded path is reproducible after the thread fix.  0 = policy
 * default.  The JS bridge's setVideoThreadLimitForTest mirrors it; the HAR surface does not
 * export it. */
void playback_set_video_thread_limit_for_test(int limit);

/* 2026-12-24 TEST HOOK (not public API): the audio renderer's actual volume, [0,1] — -1 when
 * the instance has no audio path.  The JS bridge's audioVolumeForTest mirrors it; the HAR
 * surface does not export it. */
float playback_audio_volume_for_test(int handle);

/* The V-flip switch (render_gles.h has the measurements): 1 mirrors the quad's V axis, for GL
 * stacks that keep textbook GL semantics — the emulator's passthrough draws the authored quad
 * upside down there.  Remembered per instance, so a call before bind still lands on the
 * renderer that bind creates.  Default 0.  The demo sets it from the platform predicate
 * (productModel === 'emulator'); a real device keeps the authored shape until re-measured. */
void playback_set_render_flip(int handle, int on);

/* Task 2.6: speed in [0.5, 2.0] — Sonic's speed/pitch pair on the audio path, pace division
 * on the video-only path (the spec's video-only rule).  Out-of-range values are ignored.
 * Safe to call during playback. */
void playback_set_speed(double speed);

/* The two clocks, microseconds — the sync measurement's primitives.  audio = what the
 * hardware is playing (GetTimestamp mapped through the speed — audio.h); video = pts of the
 * last frame handed to the screen.  -1 = not running / no such path. */
void playback_clocks(long long *audio_us, long long *video_us);

/* Task 3.1's panel status — the progress bar's three numbers, microseconds.  position = the
 * audio clock when there is an audio path, else the video clock (the spec's video-only rule);
 * buffered = position + what the audio ring holds ahead of the hardware (audio.h: on this
 * path the ring IS the buffer — the video path reads per-frame); duration = the container's,
 * -1 when it reports none.  All -1 when nothing is prepared. */
void playback_status(long long *position_us, long long *buffered_us, long long *duration_us);

/* Task 3.2's gesture verbs.  Seek: the UI thread sets the target (µs, absolute media time);
 * the PLAYBACK thread performs it — the demuxer belongs to that thread (the audio thread
 * consumes a queue, not the demuxer), so the seek lands at the top of the loop:
 * av_seek_frame(container, -1, target, BACKWARD) — a PLAYER lands on the keyframe at/before
 * the target and the decoder drops to the exact point (the subtitle module's no-BACKWARD
 * choice was the reference CLI's input-seek semantics; a player does what a player does —
 * D3's "seek 语义要做对" line).  Both decoders then flush (the audio half through
 * audio_flush's request), the pacing anchor resets, the audio queue/ring/Sonic drain.
 * Volume [0,1] forwards to the audio path (audio.h); a video-only source stores it — there
 * is no audio to volume yet. */
void playback_seek(long long target_us);
void playback_set_volume(double vol);

/* Task 3.3's audio-track switch.  The JS thread only sets the request (the demuxer belongs to
 * the playback thread — the seek pattern); the loop-top block reads the new stream's params,
 * moves the routing, and hands the params to audio_select_track, which runs the decoder half
 * on the audio thread (audio.h states the thread rules and the renderer-format constraint).
 * The ArkTS verb is selectAudioTrack; the data-driven panel's track entries drive it — the
 * host's callbacks, not panel constants (the spec's point). */
void playback_select_audio_track(int stream_index);

/* Stop, join, tear the pipeline down.  Idempotent when nothing is running. */
void playback_stop(void);

#endif /* CYPLAYER_PLAYBACK_H */
