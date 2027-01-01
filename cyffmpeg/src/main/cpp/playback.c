/*
 * Task 2.4's playback loop — see playback.h for the shape and the scope.
 *
 * The software decoder is the only one that runs on this emulator (the hardware path's buffers
 * are not app-addressable here — measured 2026-10-23, pinned in HwDecode.test.ets), and the
 * goldens' video decodes to yuv420p, which is exactly what the render layer eats.  A frame whose
 * format is not yuv420p is logged and skipped — the RGB fallback path is task 2.5's, not this
 * file's.
 */
#include "playback.h"
#include "render_gles.h"
#include "xcomp.h"
#include "demux.h"
#include "audio.h"
#include "subtitles.h"   /* task 3.6: the live subtitle path — the strip + the timing rule */
#include "xcomp.h"       /* task 4.1: the surface registry (D10's bind side) */
#include "video_threads.h"   /* fix-4k-hevc-playback D1: the shared video thread policy */
#include "hw_backend.h"      /* hardware decode main path (dlopen client; decoder in @cy/harmonyos-hwdecode) */
#include "hw_bridge.h"       /* CYHW_PIXEL_* codes the hw_play_frame reports */

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>
#include <unistd.h>   /* usleep — the surface wait and the EOF hold */

#include <libavformat/avformat.h>
#include <libavformat/avio.h>
#include <libavcodec/avcodec.h>
#include <libavcodec/codec.h>
#include <libavcodec/codec_id.h>
#include <libavcodec/codec_par.h>
#include <libavcodec/packet.h>
#include <libavutil/avutil.h>
#include <libavutil/pixfmt.h>     /* AV_PIX_FMT_YUV420P — the one format this path draws */
#include <libavutil/error.h>
#include <libavutil/frame.h>
#include <libavutil/mem.h>
#include <libavutil/pixdesc.h>   /* (not needed for the call itself, but swscale's enums want pixfmt) */
#include <libavutil/rational.h>
#include <libswscale/swscale.h>  /* the RGB fallback's format conversion (task 2.5) */

#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

struct playback {
  int handle;                     /* task 4.1: 0 = the legacy default instance; 1+ = registry.
                                     The instance lives independently of any surface (D10). */
  struct renderer *r;             /* task 4.1: this instance's render context — built on bind,
                                     released on unbind (the survival boundary: it does NOT
                                     survive; position/speed/volume/tracks do) */
  struct demux_source src;
  AVCodecContext *avctx;
  AVFrame *frame;
  /* Resize redraw (2026-12-22): a ref of the frame on screen — when the surface is resized while
   * no new frames are arriving (paused / EOF hold) the compositor would stretch the old buffer;
   * the wait loops call redraw_last() with this ref at the new viewport.  redraw_left is a small
   * budget set by playback_resize (UI thread) and drawn down by the playback thread: one redraw
   * is not enough — measured, the first swap after the window resize could still land in a
   * stale-geometry buffer, so the loops keep redrawing for ~1-2 s. */
  AVFrame *last_frame;
  volatile int redraw_left;   /* resized redraw budget: drawn down by the wait loops */
  pthread_t th;
  volatile int stop;
  volatile int paused;            /* task 2.7: the pacing flag — see the pause note in pace() */
  int prepared;                   /* opened, thread not started (playback_play starts it) */
  /* Task 6.3b: an open in flight on its own thread (prepare_async).  `cancel_prepare` is the
   * caller's give-up flag — it is also what demux's interrupt callback reads, so stop() during
   * an open never has to touch avformat.  `default_slot` marks the struct that will become
   * g_pb when its open succeeds (the async default path allocates before it opens). */
  volatile int preparing;
  volatile int cancel_prepare;
  int default_slot;
  int stream_index;
  AVRational tb;                  /* the stream's time base — the same conversion decode.c uses */
  int fallback_logged;            /* the spec's one log event, once per session */
  struct audio *audio;            /* task 2.6: NULL when the source has no audio stream —
                                     video-only sources pace on the monotonic clock / speed */
  int audio_index;                /* the audio stream's avformat index, -1 when none */
  double speed;                   /* [0.5, 2.0] — the user decision from the settings discussion */
  long long last_drawn_pts;       /* the video clock: pts of the last frame handed to the screen */
  long long survived_position_us; /* task 4.2 (D10): the master position, copied from the clock
                                   * each loop iteration — the clocks are mechanism (they die on
                                   * unbind); this field is state, it survives.  status_core
                                   * reports THIS, so the position reads the same live and after
                                   * a recycle. */
  int resume_on_play;             /* task 1.3: set by unbind — the next play rebuilds the decode
                                   * clock AT survived_position_us instead of zero.  Explicit
                                   * stop does not set it (stop-then-play stays a fresh start);
                                   * a prepare with a different source clears it. */
  char *url;                      /* the prepared source — a new URL resets the survival state
                                   * (the position belongs to a stream, not to the instance) */
  volatile long long frames_drawn, frames_dropped;  /* task 4.4 (spec 无静默丢帧): the sync
                                   * budget's two outcomes, counted per instance — the loop
                                   * writes, JS reads (the house cross-thread pattern).  A drop
                                   * under load is the spec's allowed degradation; a drop nobody
                                   * can see is what the spec forbids. */
  volatile long long seek_us;     /* task 3.2: the gesture seek — UI sets, the loop performs
                                     (playback.h); -1 = none pending */
  double volume;                  /* task 3.2 [0,1] — forwarded to the audio path (audio.h) */
  volatile int track_req;         /* task 3.3: the track switch — JS sets, the loop performs
                                     (the seek pattern; playback.h states the thread rules) */
  volatile int sub_req;           /* task 3.6: the subtitle switch — same pattern; -1 is the
                                     loop's 'no request' sentinel, so OFF is -2 */
  /* Task 5.5 (spec 截图): the shot request — JS sets shot_req, the loop answers it on the gl
   * thread (the readback before the draw — the back buffer then holds the displayed frame);
   * the answer lands in shot_px under shot_m, and the JS side takes it.  0 = none pending. */
  int fallback_took;              /* task 5.5: 1 = this session took the RGB fallback path (the
                                     * first engagement log is the same edge) — the screenshot
                                     * verb asks this to answer from the live path */
  int force_fallback;            /* task 6.2 test hook: even yuv420p takes the RGB path (playback.h) */
  /* Hardware decode main path (hw_backend.h): use_hw 1 = video frames come from
   * libcyhwdecode (via dlopen) instead of the software avctx.  hw_last is the last hardware
   * frame drawn — its output buffer stays held by the decoder until the next frame arrives, so
   * the pause / resize redraw paths can replay it. */
  struct hw_play *hw;
  int use_hw;
  int hw_pref;                   /* the hardwareDecode preference (playback_set_hw_decode): 1 =
                                  * hardware main path (default), 0 = force software.  Read by
                                  * prepare_core when it decides whether to open the hw session. */
  struct hw_play_frame hw_last;   /* last drawn hw frame — planes point into hw_copy */
  unsigned char *hw_copy;         /* playback-owned packed Y+chroma copy for redraws */
  size_t hw_copy_cap;
  int hw_have_last;
  int hw_logged_frames;
  int hw_bad_pix_logged;
  int render_flip;               /* 1 = mirror V in the renderer (playback_set_render_flip) */
  int mode;                      /* task 4.4 (D-ux7): this instance's render mode — the field is
                                  * the instance's (survives unbind like speed/volume); the
                                  * renderer's mode is applied from it on bind and on set */
  volatile int shot_req;
  pthread_mutex_t shot_m;
  unsigned char *shot_px;         /* malloc'd RGBA, as glReadPixels answered it (bottom-up) */
  unsigned int shot_w, shot_h;
  char shot_err[128];             /* the readback's failure, if any (the JS side throws it) */
  int sub_index;                  /* the live subtitle stream — loop-owned (this thread decodes it) */
  AVCodecContext *sub_avctx;      /* the subtitle decoder, opened on this thread */
  /* fix-4k-hevc-playback D3: recoverable sustained-lag degradation — ALL of these are
   * playback-thread-only (the loop owns the decoder; skip_frame is toggled between
   * receives, never from another thread).  level: 0 = normal, 1 = NONREF. */
  int degrade_level;
  long long late_run_start_us;    /* mono clock of the current consecutive-late run's first drop; 0 = none */
  int late_run_drops;
  long long ontime_run_start_us;  /* mono clock of the first on-time draw after the last drop; 0 = none */
  int ontime_run_drawn;
  /* D3 supplement (2026-12-24): lag resync — when sustained lag outlives the skip (or the
   * stream has no reference-independent pictures to skip at all — the LG 4K60 demo is 100 %
   * reference slices), the loop jumps the clock forward to the next clean keyframe and
   * restarts both halves there.  Playback-thread-only, like the degrade fields above. */
  long long last_late_us;         /* how late the last dropped frame was (pace() sets it) */
  long long resync_request_us;    /* stream time to jump to; -1 = none pending */
  long long last_resync_mono_us;  /* mono clock of the last jump — the cooldown anchor */
  int resync_count;               /* jumps performed this session (diagnostic) */
  long long resync_grace_until_us; /* mono clock until which pace() relaxes the budget (priming) */
};

static struct playback *g_pb;     /* the DEFAULT instance (handle 0) — the legacy entry points
                                     drive this one; the pre-4.1 call shapes stay untouched */

/* ---- task 4.1: the instance registry (D10) ---- */

static struct playback *g_inst[PLAYBACK_MAX_INSTANCES];

/* Task 6.3b: the default instance's struct, while its async open is in flight.  It is not g_pb
 * yet (that assignment is the success path's), but a second default prepare must not start. */
static struct playback *g_default_pending;

/* The V-flip ask, held at file scope because the demo calls it in aboutToAppear — before the
 * default instance exists (that one is born in playback_prepare).  New instances inherit it. */
static int g_pending_flip;

/* The hardwareDecode preference for the LEGACY default slot (handle 0), which is re-allocated
 * on every open — a set before prepare (or across a stop->play re-open) must survive that
 * re-alloc, so the default instance inherits this at birth (the g_pending_flip shape).
 * Registry instances carry their own per-instance hw_pref instead.  Default 1 = hardware. */
static int g_pending_hw_pref = 1;

/* fix-4k-hevc-playback 3.2: the test-only video thread cap override (video_threads.h states
 * the contract; 0 = policy default).  One definition for both open sites. */
int g_video_threads_test_cap;

/* The loop's sentinels — the struct's zero is 0, and 0 is a real stream index (3.6 measured
 * the cost of forgetting this) — plus the survival-boundary defaults (volume/speed: the spec's
 * list of what lives through unbind starts at these).  Both create and the legacy prepare
 * call this. */
static void init_defaults(struct playback *p) {
  p->survived_position_us = 0;   /* task 4.2: the state that outlives the mechanism (D10) */
  p->last_drawn_pts = -1;        /* no frame drawn yet — 0 would claim a frame at t=0 (task 1.3:
                                  * the loop copies this into the survived field, so the copy
                                  * must not go backwards before the first draw) */
  p->resume_on_play = 0;         /* set by unbind only (the recycle boundary) */
  p->frames_drawn = p->frames_dropped = 0;   /* task 4.4: the counters the spec's criterion reads */
  p->degrade_level = 0;          /* D3: a new session starts at normal pace */
  p->late_run_start_us = 0;
  p->late_run_drops = 0;
  p->ontime_run_start_us = 0;
  p->ontime_run_drawn = 0;
  p->last_late_us = 0;
  p->resync_request_us = -1;     /* D3 supplement: no lag resync pending in a new session */
  p->last_resync_mono_us = 0;
  p->resync_count = 0;
  p->resync_grace_until_us = 0;
  p->seek_us = -1;
  p->track_req = -1;
  p->sub_req = -1;
  p->sub_index = -1;
  p->audio_index = -1;
  p->volume = 1.0;
  p->speed = 1.0;
  p->mode = 0;                   /* task 4.4: LETTERBOX — the renderer's calloc'd default, so the
                                  * field and the renderer agree before anyone sets anything */
  p->hw_pref = 1;                /* hardware main path is the shipped default (D6); the legacy
                                  * default slot overrides this with g_pending_hw_pref at birth */
  p->shot_req = 0;               /* task 5.5: no shot pending (0 = none — no sentinel needed) */
  pthread_mutex_init(&p->shot_m, NULL);   /* the struct's zero is not a valid mutex — init here
                                           * (the 3.6 sentinel lesson reads the same way) */
}

static struct playback *resolve(int handle) {
  if (handle == 0)
    return g_pb;
  if (handle >= 1 && handle <= PLAYBACK_MAX_INSTANCES)
    return g_inst[handle - 1];
  return NULL;
}

int playback_create(void) {
  struct playback *p;
  int i;

  for (i = 0; i < PLAYBACK_MAX_INSTANCES; i++) {
    if (!g_inst[i]) {
      p = calloc(1, sizeof *p);
      if (!p)
        return 0;
      p->handle = i + 1;
      init_defaults(p);
      p->render_flip = g_pending_flip;   /* platform-level fact, inherited by new instances */
      g_inst[i] = p;
      return p->handle;
    }
  }
  return 0;   /* the registry is full — the cap is 4.4's to measure; this one is provisional */
}

/* The instance is gone; its settings go with it.  The caller (the ArkTS machine) stops FIRST —
 * the spec's 实例销毁释放资源 counts (threads, audio sessions, render contexts) are the proof
 * that stop really released them. */
void playback_destroy(int handle) {
  struct playback *p = resolve(handle);

  if (!p || p == g_pb)
    return;                       /* the default instance is not a registry slot */
  if (p->prepared || p->th)
    return;                       /* not torn down — stop first (the machine's own edges) */
  if (p->preparing)
    return;                       /* task 6.3b: the opening thread still owns the struct */
  for (int i = 0; i < PLAYBACK_MAX_INSTANCES; i++)
    if (g_inst[i] == p)
      g_inst[i] = NULL;
  pthread_mutex_destroy(&p->shot_m);   /* task 5.5: the shot answer's lock */
  free(p->shot_px);                    /* and whatever the loop answered after the last take */
  free(p->url);                        /* task 1.3: the prepared source's copy */
  free(p);
}

/* D10's bind/unbind — the xcomp registry does the surface work; the instance keeps the
 * renderer pointer it is handed (the loop draws through p->r, falling back to the default
 * slot for the legacy instance).  The survival boundary: the render context does NOT survive
 * unbind; position/speed/volume/tracks (the instance's own fields) do. */
int playback_bind(int handle, const char *surface_id, int w, int h, char *err, size_t errlen) {
  struct playback *p = resolve(handle);
  struct renderer *r = NULL;

  if (!p) {
    snprintf(err, errlen, "bind: no such instance");
    return -1;
  }
  if (xcomp_bind(handle, surface_id, w, h, &r, err, errlen) != 0)
    return -1;
  p->r = r;
  /* A flip asked for before the bind (the demo sets it at startup, prepare comes later) lands
   * here — the renderer did not exist when the setter ran. */
  if (r && p->render_flip)
    renderer_set_flip(r, 1);
  /* Task 4.4: the mode lands here the same way — the renderer died on the last unbind (the
   * survival boundary), the field on the instance did not. */
  if (r)
    renderer_set_mode(r, p->mode);
  return 0;
}

void playback_unbind(int handle) {
  struct playback *p = resolve(handle);

  if (!p)
    return;
  /* Task 6.3b: an open in flight is writing into this struct (and reads p->r for the shot hook).
   * Record the ask and cancel; the ArkTS side re-issues unbind after the terminal event, so the
   * EGL teardown still happens on the thread that built the context. */
  if (p->preparing) {
    p->cancel_prepare = 1;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback: unbind during an open — cancelling, the caller re-issues");
    return;
  }
  /* D10 (task 4.2): unbind tears down the MECHANISM on a playing instance — join the loop
   * first (the EGL teardown belongs to that thread and runs on its exit, before the renderer
   * is freed below), then close the audio path, the decoders, the demuxer, free the surface.
   * The STATE survives: the state machine value, survived_position_us, speed, volume, the
   * selected tracks — the library does not auto-change the play state (the spec); the
   * integrator's policy drives the next play/stop.  The page's stop-then-unbind policy lands
   * here already stopped; the spec's race scenarios land here mid-flight. */
  if (p->th) {
    p->stop = 1;
    pthread_join(p->th, NULL);
    p->th = 0;
  }
  /* Task 1.3: freeze the master position BEFORE the clocks die (the loop's last copy may be
   * one pause-wait stale).  audio first (the hardware truth), then the video clock; a clock
   * that never answered (-1) leaves the field alone.  And mark the recycle: the next play
   * rebuilds the decode clock at this position — the device account (2026-11-07) read 0 µs
   * here and did not continue. */
  {
    long long live = p->audio ? audio_clock_us(p->audio) : -1;
    if (live < 0)
      live = p->last_drawn_pts;
    if (live >= 0)
      p->survived_position_us = live;
    p->resume_on_play = 1;
  }
  if (p->audio) {
    audio_close(p->audio);
    p->audio = NULL;
  }
  if (p->hw) {
    hw_play_close(p->hw);
    p->hw = NULL;
  }
  p->use_hw = 0;
  p->hw_have_last = 0;
  free(p->hw_copy);
  p->hw_copy = NULL;
  p->hw_copy_cap = 0;
  if (p->frame)
    av_frame_free(&p->frame);
  if (p->last_frame)
    av_frame_free(&p->last_frame);
  p->redraw_left = 0;
  if (p->avctx)
    avcodec_free_context(&p->avctx);
  if (p->sub_avctx)
    avcodec_free_context(&p->sub_avctx);
  demux_close(&p->src);
  p->prepared = 0;
  xcomp_unbind(handle);
  p->r = NULL;
}

/* Surface resize (playback.h, 2026-12-22): a surface fact like bind/unbind — the instance's
 * state is not consulted or changed; the xcomp registry resolves the renderer by handle
 * (0 = the legacy default slot g_r, i.e. the registerXComponent path). */
int playback_resize(int handle, int w, int h) {
  int rc = xcomp_resize(handle, w, h);
  struct playback *p = resolve(handle);
  if (rc == 0 && p)
    p->redraw_left = 24;   /* keep redrawing for ~1-2 s: the first swap after a window resize can still land in a stale-geometry buffer (measured: entering fullscreen paused left a squashed frame) */
  return rc;
}

static playback_event_fn g_event_cb;   /* task 2.7: the ArkTS event bridge (playback.h) */

void playback_set_event_cb(playback_event_fn fn) {
  g_event_cb = fn;
}

/* Task 3.5: the shared emit entry (the header states the callers).  The completed edge above
 * keeps its own direct call — it checks !p->stop first, which is this function's business. */
void playback_emit_event(const char *event, int code, const char *msg,
                         long long start_us, long long end_us, int instance) {
  if (g_event_cb)
    g_event_cb(event, code, msg, start_us, end_us, instance);
}

static playback_rgb_sink_fn g_rgb_sink;   /* set by the NAPI layer — see playback.h */

void playback_set_rgb_sink(playback_rgb_sink_fn fn) {
  g_rgb_sink = fn;
}

/* Task 2.5's RGB fallback — see playback.h: swscale converts the frame to RGBA (the format the
 * UI layer's PixelMap wants), the sink crosses the bridge.  The buffer is freed the moment the
 * sink returns — the sink must take what it needs before returning (the NAPI side copies into
 * its packet; the fallback path is allowed to copy, that is what makes it the fallback). */
static void rgb_fallback(struct playback *p, AVFrame *f) {
  struct SwsContext *sws;
  uint8_t *rgba = NULL;
  uint8_t *dst[4];
  int dst_ls[4];

  if (!g_rgb_sink) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback: frame format %d is not yuv420p and no fallback sink is set — skipped",
                 f->format);
    return;
  }
  p->fallback_took = 1;   /* task 5.5: the screenshot verb answers from the live path */
  if (!p->fallback_logged) {
    p->fallback_logged = 1;
    OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                 "playback: RGB fallback engaged — frame format %{public}d cannot take the YUV path",
                 f->format);
  }
  rgba = malloc((size_t)f->width * (size_t)f->height * 4);
  if (!rgba)
    return;
  dst_ls[0] = f->width * 4;
  dst[0] = rgba;
  sws = sws_getContext(f->width, f->height, (enum AVPixelFormat)f->format,
                       f->width, f->height, AV_PIX_FMT_RGBA, SWS_POINT, NULL, NULL, NULL);
  if (sws) {
    if (sws_scale(sws, (const uint8_t *const *)f->data, f->linesize, 0, f->height, dst, dst_ls) > 0)
      g_rgb_sink(rgba, f->width, f->height, dst_ls[0], p->handle);
    sws_freeContext(sws);
  } else {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                 "playback: sws_getContext(%d -> RGBA) failed", f->format);
  }
  free(rgba);
}

/* Draw when the frame's pts comes due — or drop it, which is the other half of sync: a frame
 * the clock is more than the budget past is not worth drawing late.  With audio, pace to the
 * audio clock (the hardware truth — audio.h); without, the monotonic clock divided by speed
 * (the spec's video-only rule).  Returns 1 to draw, 0 to drop. */
#define SYNC_BUDGET_US 100000   /* the spec's number — the same budget the 10-min test asserts */
/* D3 supplement (2026-12-24): a lag resync restarts the decoder pipeline (frame threads need
 * a few frames to fill), so the first frames after a restart surface 1-4 frame-times late by
 * construction.  Without a priming allowance the restart itself would drop them again
 * (measured on the emulator: 4 frame threads ≈ 130 ms > the 100 ms budget, so a fresh
 * resync drew nothing).  For RESYNC_GRACE_US of wall clock after a restart the budget is
 * relaxed to RESYNC_GRACE_BUDGET_US; the normal budget applies after. */
#define RESYNC_GRACE_US 500000
#define RESYNC_GRACE_BUDGET_US 400000

static long long mono_us(void);

/* Resize redraw (2026-12-22) — defined after shot_answer; forward-declared for pace()'s pause
 * hold, which parks the playback thread mid-stream when paused. */
static void redraw_last(struct playback *p, struct renderer *r);
static int seek_container(struct playback *p, long long target_us);

static int pace(struct playback *p, long long pts_us, int *have_t0, struct timespec *t0) {
  struct timespec now, ts;
  long long elapsed_us, due_us;
  long long budget = SYNC_BUDGET_US;

  /* Task 2.7's pause, the video side: hold here until resumed, then pace as if never
   * interrupted.  The audio path needs nothing more — the renderer pause freezes the
   * hardware clock and the sleeps below do the waiting (audio.h's mechanism) — but the
   * monotonic path's elapsed clock keeps running through a pause, so without this flag a
   * paused video-only source would fall out of the drop budget frame by frame. */
  while (p->paused && !p->stop) {
    redraw_last(p, NULL);
    usleep(50000);
  }
  if (p->stop)
    return 0;
  if (mono_us() < p->resync_grace_until_us)
    budget = RESYNC_GRACE_BUDGET_US;   /* D3 supplement: decoder priming after a resync */

  if (pts_us < 0)
    return 1;   /* no pts — draw immediately (there is nothing to pace against) */
  if (p->audio) {
    long long clock = audio_clock_us(p->audio);
    /* An unanchored clock used to mean "draw now".  That is right for the first frames of a
     * healthy stream and catastrophic when the stream never anchors (a refused or dead
     * output): the loop then runs at demux speed and consumes the whole file in a fraction
     * of a second — the list stage's ~1.6 s teardown loop started exactly there (2026-12-05:
     * EOF -> stop -> surface unbound -> LazyForEach re-runs -> rebind -> EOF).  Falling
     * through to the monotonic clock below is safe: it never waits on the audio thread, so
     * the deadlock the old shortcut feared — the anchor needs THIS thread to demux — cannot
     * happen. */
    if (clock >= 0) {
      for (;;) {
        if (p->stop)
          return 0;
        if (clock >= pts_us) {
          p->last_late_us = clock - pts_us;   /* D3 supplement: the resync jump targets pts + this */
          return (clock - pts_us <= budget) ? 1 : 0;
        }
        redraw_last(p, NULL);   /* paused mid-stream this loop is the thread's parking spot */
        long long wait_us = pts_us - clock;
        usleep((unsigned)(wait_us > 20000 ? 20000 : wait_us));
        clock = audio_clock_us(p->audio);
      }
    }
  }
  if (!*have_t0) {
    /* Anchor so the FIRST frame is due NOW and the pts remain absolute: t0 = now − pts/speed.
     * Anchoring at plain now would charge the whole pts as a sleep budget — invisible for a
     * play-from-zero whose first pts is ~0, but a resume/seek to 4 s would freeze for 4 s
     * (task 1.3 measured the resume case; the seek case had the same latent stall). */
    clock_gettime(CLOCK_MONOTONIC, t0);
    long long back_ns = (long long)(pts_us / (p->speed > 0.0 ? p->speed : 1.0)) * 1000;
    t0->tv_sec -= (time_t)(back_ns / 1000000000LL);
    back_ns %= 1000000000LL;
    t0->tv_nsec -= (long)back_ns;
    if (t0->tv_nsec < 0) {
      t0->tv_nsec += 1000000000L;
      t0->tv_sec -= 1;
    }
    *have_t0 = 1;
    return 1;
  }
  clock_gettime(CLOCK_MONOTONIC, &now);
  elapsed_us = (long long)(now.tv_sec - t0->tv_sec) * 1000000LL +
               (now.tv_nsec - t0->tv_nsec) / 1000;
  due_us = (long long)(pts_us / p->speed) - elapsed_us;
  if (due_us < -budget) {
    p->last_late_us = -due_us;   /* monotonic path: the same lag bookkeeping as the audio one */
    return 0;   /* monotonic path can fall behind too — same budget, same rule */
  }
  if (due_us > 0) {
    ts.tv_sec = (time_t)(due_us / 1000000);
    ts.tv_nsec = (long)(due_us % 1000000) * 1000;
    nanosleep(&ts, NULL);
  }
  return 1;
}

/* fix-4k-hevc-playback D3 — recoverable sustained-lag degradation.  The playback loop is the
 * only owner of the decoder, so the state lives here: when frames stay late past the wall-
 * clock threshold, STOP DECODING non-reference pictures (skip_frame removes decoder WORK —
 * dropping already-decoded output forever is what froze the picture while state stayed
 * "playing").  Enter once per episode at NONREF (and never past it — see degrade_note_late
 * for why the BIDIR step was removed on 2026-12-23), recover after a quiet on-time run.
 * A seek ends the episode: the loop clears the skip before the flushed decoder restarts
 * (a stale skip outlives the seek and the post-seek picture stays empty).  The events are
 * additive on the existing bridge; counters stay the machine-readable evidence.
 * Thresholds are internal constants (design D3; settled from measurement, not a public knob). */
#define DEGRADE_AFTER_US 1000000   /* sustained late for 1 s of wall clock ... */
#define DEGRADE_MIN_DROPS 12       /* ... and at least this many dropped frames */
#define RECOVER_AFTER_US 1000000   /* quiet on-time run for 1 s ... */
#define RECOVER_MIN_DRAWN 8        /* ... with at least this many frames actually drawn */
/* D3 supplement — lag resync (2026-12-24).  A degraded run that is STILL late (another 1 s
 * with >= 12 drops) has proven the skip cannot buy real time back — either the device is too
 * far below the stream's rate, or (measured on the LG 4K60 demo, 2026-12-23: 100 % of its
 * slices are reference pictures) the skip had nothing to shed in the first place.  Dropping
 * every late frame forever is the "Playing but zero frames" freeze again, so the loop jumps
 * the clock forward to the next clean keyframe (>= the clock) and restarts BOTH halves there:
 * audio is flushed the moment the keyframe is in hand, so the clock re-anchors on the first
 * frame read after that point and video starts from the same keyframe.  The picture keeps
 * advancing (skipping the lag), in sync, at whatever rate the device can carry. */
#define RESYNC_AFTER_US 1000000       /* degraded + still late for another 1 s ... */
#define RESYNC_MIN_DROPS 12           /* ... and at least this many dropped frames -> jump */
#define RESYNC_COOLDOWN_US 1000000    /* at most one jump per second of wall clock */
#define RESYNC_SCAN_MAX_PKTS 900      /* give up scanning for the restart keyframe after this */

static long long mono_us(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long long)ts.tv_sec * 1000000LL + ts.tv_nsec / 1000;
}

/* Ask the loop (this thread) for a jump to `now_stream_us` — the clock's position when the
 * frame was judged late.  The loop performs it at the top of its next iteration. */
static void resync_request(struct playback *p, long long now_stream_us) {
  long long now = mono_us();

  if (now_stream_us < 0 || p->resync_request_us >= 0 || p->paused || p->stop)
    return;
  if (now - p->last_resync_mono_us < RESYNC_COOLDOWN_US)
    return;
  p->resync_request_us = now_stream_us;
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "decode resync: requested at %{public}lld us (late %{public}lld us, %{public}d drops)",
               now_stream_us, p->last_late_us, p->late_run_drops);
}

/* One late (dropped) frame, called on the playback thread only.  `now_stream_us` is the
 * stream time the clock had reached when the frame was judged late (pts + how late it was) —
 * the place a lag resync jumps from. */
static void degrade_note_late(struct playback *p, long long now_stream_us) {
  long long now = mono_us();

  p->ontime_run_start_us = 0;
  p->ontime_run_drawn = 0;
  if (!p->late_run_start_us)
    p->late_run_start_us = now;
  p->late_run_drops++;
  if (p->paused)
    return;
  if (p->degrade_level == 0) {
    if (now - p->late_run_start_us < DEGRADE_AFTER_US || p->late_run_drops < DEGRADE_MIN_DROPS)
      return;
    /* One level only: AVDISCARD_NONREF drops exactly the reference-independent pictures, so
     * the reference chains stay intact by construction.  There is no safe second step:
     * AVDISCARD_BIDIR in FFmpeg's HEVC decoder drops every B slice, and HEVC's hierarchical B
     * frames ARE references — measured on the LG 4K60 demo (2026-12-23, DEL-AL20): 92
     * "Could not find ref with POC" errors and the picture crawled at ~4 fps after that
     * escalation.  Staying at NONREF is the design's "never beyond discarding
     * reference-independent pictures" (D3).  The in-loop filters (deblocking + SAO) are the
     * other piece of steady-state work that can be shed without touching any reference: they
     * only shape the output picture, so skip_loop_filter = ALL is the quality-for-speed half
     * of the degraded state (restored on recovery and on a seek like skip_frame). */
    p->degrade_level = 1;
    p->avctx->skip_frame = AVDISCARD_NONREF;
    p->avctx->skip_loop_filter = AVDISCARD_ALL;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "decode degraded: level=1 (NONREF + skip_loop_filter) after %{public}d drops in %{public}d us",
                 p->late_run_drops, (int)(now - p->late_run_start_us));
    playback_emit_event("degraded", 0, "", 0, 0, p->handle);
    /* The 1 s of sustained late that earned the entry is evidence enough — ask for the jump
     * right away (the degraded branch below asks again whenever a later run stays late). */
    resync_request(p, now_stream_us);
    p->late_run_start_us = now;
    p->late_run_drops = 0;
    return;
  }
  /* Degraded and still late: another sustained run inside the degraded state — jump. */
  if (now - p->late_run_start_us >= RESYNC_AFTER_US && p->late_run_drops >= RESYNC_MIN_DROPS)
    resync_request(p, now_stream_us);
}

/* One on-time drawn frame, same thread. */
static void degrade_note_ontime(struct playback *p) {
  long long now = mono_us();

  p->late_run_start_us = 0;
  p->late_run_drops = 0;
  if (!p->ontime_run_start_us)
    p->ontime_run_start_us = now;
  p->ontime_run_drawn++;
  if (p->degrade_level > 0 &&
      now - p->ontime_run_start_us >= RECOVER_AFTER_US &&
      p->ontime_run_drawn >= RECOVER_MIN_DRAWN) {
    p->degrade_level = 0;
    p->avctx->skip_frame = AVDISCARD_DEFAULT;
    p->avctx->skip_loop_filter = AVDISCARD_DEFAULT;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "decode recovered: %{public}d on-time frames over %{public}d us",
                 p->ontime_run_drawn, (int)(now - p->ontime_run_start_us));
    playback_emit_event("recovered", 0, "", 0, 0, p->handle);
  }
}

/* Task 5.5: the renderer calls this right before the swap (render_gles.h's hook) — the back
 * buffer holds the frame just drawn, the frame about to be displayed.  Answer a pending shot
 * here; the JS side's poll (playback_screenshot) takes it.  Runs on the gl thread with the
 * context current — the readback's rule. */
static void shot_answer(struct renderer *r, void *arg) {
  struct playback *p = (struct playback *)arg;
  unsigned char *px = NULL;
  unsigned int sw = 0, sh = 0;
  char err[128];

  if (!p->shot_req)
    return;
  p->shot_req = 0;
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "shot hook fired — answering");   /* task 6.2 diag */
  if (renderer_readback(r, &px, &sw, &sh, err, sizeof err) == 0 && px) {
    pthread_mutex_lock(&p->shot_m);
    free(p->shot_px);
    p->shot_px = px; p->shot_w = sw; p->shot_h = sh;   /* the JS side takes it */
    pthread_mutex_unlock(&p->shot_m);
  } else if (err[0]) {
    pthread_mutex_lock(&p->shot_m);
    snprintf(p->shot_err, sizeof p->shot_err, "%s", err);
    pthread_mutex_unlock(&p->shot_m);
  }
}

/* Resize redraw (2026-12-22): called from the paused / EOF wait loops — when the surface was
 * resized (fullscreen / rotation) while no new frames arrive, redraw the held frame at the new
 * viewport.  Measured on the emulator: entering fullscreen at EOF stretched the old buffer. */
static void redraw_last(struct playback *p, struct renderer *r) {
  AVFrame *f = p->last_frame;
  if (p->redraw_left <= 0)
    return;
  if (p->use_hw) {
    int cf;
    if (!p->hw_have_last)
      return;
    p->redraw_left--;
    if (!r)
      r = p->r ? p->r : xcomp_renderer();
    if (!r)
      return;
    if (p->hw_last.pix == CYHW_PIXEL_NV12) cf = RENDER_CHROMA_NV12;
    else if (p->hw_last.pix == CYHW_PIXEL_NV21) cf = RENDER_CHROMA_NV21;
    else if (p->hw_last.pix == CYHW_PIXEL_YUV420P) cf = RENDER_CHROMA_PLANAR;
    else return;
    renderer_draw_hw(r, p->hw_last.y, p->hw_last.stride, p->hw_last.u, p->hw_last.v,
                     p->hw_last.chroma_stride, cf, p->hw_last.width, p->hw_last.height,
                     AVCOL_SPC_UNSPECIFIED, AVCOL_RANGE_UNSPECIFIED);
    return;
  }
  p->redraw_left--;
  if (!r)
    r = p->r ? p->r : xcomp_renderer();   /* pace()'s pause hold has no renderer at hand */
  if (!r || !f || !f->data[0] || f->format != AV_PIX_FMT_YUV420P) {
    p->redraw_left = 0;   /* headless / RGB-fallback path: the Image view resizes on its own */
    return;
  }
  renderer_draw(r, f->data[0], f->linesize[0], f->data[1], f->linesize[1],
                f->data[2], f->linesize[2], f->width, f->height,
                f->colorspace, f->color_range);
}

static void draw_frame(struct playback *p, struct renderer *r, int *have_t0,
                       struct timespec *t0) {
  AVFrame *f = p->frame;
  long long pts_us;

  /* Pace first, then route — the schedule is the pipeline's; the path is the frame's. */
  pts_us = (f->pts == AV_NOPTS_VALUE) ? -1
         : (long long)av_rescale_q(f->pts, p->tb, (AVRational){ 1, 1000000 });
  if (!pace(p, pts_us, have_t0, t0)) {
    if (!p->stop) {
      p->frames_dropped++;   /* task 4.4: the budget's other outcome — counted, so the
                              * degradation stays visible (the spec's 无静默丢帧) */
      degrade_note_late(p, pts_us >= 0 && p->last_late_us > 0 ? pts_us + p->last_late_us : -1);
    }
    return;   /* dropped: the clock ran more than the budget past this frame */
  }
  if (p->stop)
    return;
  p->frames_drawn++;   /* task 4.4: passed the budget — handed to the screen (the fallback and
                        * headless paths are the same decision, so they count too) */
  degrade_note_ontime(p);   /* D3: a quiet on-time run is the recovery evidence */
  p->last_drawn_pts = pts_us;   /* the video clock: what the screen is showing */
  /* Position fallback on the draw itself: when the audio clock has not spoken (a video-only
   * source, or the HLS startup pre-roll before audio anchors), the survived position follows
   * the drawn frame.  The demux loop also does this, but only once per read iteration — during
   * the pre-roll no frame is drawn there, and a video-only-effective stream (DASH whose MPD
   * declares video only yet exposes the mp4's audio stream, which then never delivers a packet)
   * queues every video packet to EOF and draws them in the EOF flush BELOW the loop.  Without
   * this update the position would stay frozen at 0 through that flush (measured 2026-12-26:
   * dash_mpd_opens_and_plays "clock only advanced 0 us"). */
  if (pts_us >= 0 && (!p->audio || audio_clock_us(p->audio) < 0))
    p->survived_position_us = pts_us;
  if (f->format != AV_PIX_FMT_YUV420P || p->force_fallback) {   /* task 6.2: the hook routes
	                                                   * yuv420p here too (playback.h) */
    rgb_fallback(p, f);
    return;
  }
  if (!r)
    return;   /* headless (task 2.7's test shape: no XComponent in the test process) — the
               * pacing ran, the clock is honest, there is just no screen to pay */
  /* Task 5.5 (spec 截图): the answer runs on the draw itself now — renderer_draw's shot hook
   * (shot_answer) answers right before the swap, on the frame just drawn (the frame about to
   * be displayed).  The readback is the
   * frame the user sees; the RGB-fallback path answers the last frame its sink delivered —
   * the spec's 结果一致 is checked by Screenshot.test.ets against the reference tool's own
   * extracted frame (the golden note's rule: the reference tool is the judge). */
  /* Task 5.5: the shot answer lives on the draw itself now — renderer_draw calls the hook
   * (shot_answer, registered at prepare) right before the swap, so the answer is the frame
   * just drawn.  Answering here, before the first draw, cannot work: the loop can park paused
   * before frame 0, with no context yet (measured 2026-11-02). */
  renderer_draw(r, f->data[0], f->linesize[0], f->data[1], f->linesize[1],
                f->data[2], f->linesize[2], f->width, f->height,
                f->colorspace, f->color_range);   /* task 6.2: the matrix follows the frame's tags */
  /* Resize redraw (2026-12-22): keep a ref of the frame on screen — the wait loops redraw it if
   * the surface changes size while nothing new is arriving (paused / EOF hold). */
  if (!p->last_frame)
    p->last_frame = av_frame_alloc();
  if (p->last_frame) {
    av_frame_unref(p->last_frame);
    if (av_frame_ref(p->last_frame, f) < 0)
      av_frame_unref(p->last_frame);
  }
}

/* Drain whatever the decoder has ready and draw it, paced. */
static void drain_draw(struct playback *p, struct renderer *r, int *have_t0,
                       struct timespec *t0) {
  for (;;) {
    if (avcodec_receive_frame(p->avctx, p->frame) < 0)
      return;
    draw_frame(p, r, have_t0, t0);
    av_frame_unref(p->frame);
  }
}

/* ---- hardware decode main path (hw_backend.h) ----------------------------------------- */

/* Keep a playback-owned copy of the drawn frame so pause / resize redraws stay valid after the
 * decoder takes its output buffer back (hw_play_recv releases the previous buffer on entry).
 * The copy packs Y then U/V (or the interleaved UV plane for NV12/NV21) at the decoder's own
 * row strides, so the renderer sees the same geometry as the live frame. */
static int keep_hw_frame(struct playback *p, const struct hw_play_frame *hf) {
  size_t y_sz, c_sz, need;
  unsigned char *buf;

  if (hf->pix != CYHW_PIXEL_NV12 && hf->pix != CYHW_PIXEL_NV21 && hf->pix != CYHW_PIXEL_YUV420P)
    return 0;
  if (!hf->y || !hf->u || hf->stride <= 0 || hf->height <= 0 || hf->chroma_stride <= 0)
    return 0;
  if (hf->pix == CYHW_PIXEL_YUV420P && !hf->v)
    return 0;
  y_sz = (size_t)hf->stride * (size_t)hf->height;
  c_sz = (size_t)hf->chroma_stride * (size_t)(hf->height / 2);
  need = y_sz + (hf->pix == CYHW_PIXEL_YUV420P ? 2 * c_sz : c_sz);
  if (need > p->hw_copy_cap) {
    buf = (unsigned char *)realloc(p->hw_copy, need);
    if (!buf)
      return 0;
    p->hw_copy = buf;
    p->hw_copy_cap = need;
  }
  memcpy(p->hw_copy, hf->y, y_sz);
  p->hw_last = *hf;
  p->hw_last.y = p->hw_copy;
  p->hw_last.u = p->hw_copy + y_sz;
  if (hf->pix == CYHW_PIXEL_YUV420P) {
    memcpy(p->hw_copy + y_sz, hf->u, c_sz);
    memcpy(p->hw_copy + y_sz + c_sz, hf->v, c_sz);
    p->hw_last.v = p->hw_copy + y_sz + c_sz;
  } else {
    memcpy(p->hw_copy + y_sz, hf->u, c_sz);
    p->hw_last.v = NULL;
  }
  p->hw_have_last = 1;
  return 1;
}

/* Draw one hardware-decoded frame with the same pacing / counters as draw_frame.  pace() may
 * park on the audio clock / pause wait and redraw_last() answers from the previous drawn
 * frame's copy; the new frame is copied only once it passed the pace budget. */
static void draw_frame_hw(struct playback *p, struct renderer *r, const struct hw_play_frame *hf,
                          int *have_t0, struct timespec *t0) {
  long long pts_us = hf->pts_us;
  int cf;

  if (p->hw_logged_frames < 5) {
    p->hw_logged_frames++;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback hw: frame[%{public}d] pts=%{public}lld %{public}dx%{public}d pix=%{public}d stride=%{public}d chroma=%{public}d key=%{public}d",
                 p->hw_logged_frames - 1, pts_us, hf->width, hf->height, hf->pix, hf->stride,
                 hf->chroma_stride, hf->key);
  }
  if (!pace(p, pts_us, have_t0, t0)) {
    if (!p->stop) {
      p->frames_dropped++;
      degrade_note_late(p, pts_us >= 0 && p->last_late_us > 0 ? pts_us + p->last_late_us : -1);
    }
    return;
  }
  if (p->stop)
    return;
  p->frames_drawn++;
  degrade_note_ontime(p);
  p->last_drawn_pts = pts_us;
  if (pts_us >= 0 && (!p->audio || audio_clock_us(p->audio) < 0))
    p->survived_position_us = pts_us;   /* video-clock position fallback — see draw_frame */
  if (!r)
    return;
  if (hf->pix == CYHW_PIXEL_NV12) cf = RENDER_CHROMA_NV12;
  else if (hf->pix == CYHW_PIXEL_NV21) cf = RENDER_CHROMA_NV21;
  else if (hf->pix == CYHW_PIXEL_YUV420P) cf = RENDER_CHROMA_PLANAR;
  else {
    if (!p->hw_bad_pix_logged) {
      p->hw_bad_pix_logged = 1;
      OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                   "playback hw: unexpected output pixel format %{public}d — frame not drawn", hf->pix);
    }
    return;
  }
  if (!keep_hw_frame(p, hf))
    return;
  /* The platform decoder does not tag colour metadata: UNSPECIFIED falls back to the
   * renderer's swscale rule (BT.601 for SD, BT.709 above) and limited range. */
  renderer_draw_hw(r, p->hw_last.y, p->hw_last.stride, p->hw_last.u, p->hw_last.v,
                   p->hw_last.chroma_stride, cf, p->hw_last.width, p->hw_last.height,
                   AVCOL_SPC_UNSPECIFIED, AVCOL_RANGE_UNSPECIFIED);
}

/* Pull ready frames and draw them.  0 = drained, 2 = hardware EOS, -1 = hardware failure.
 * Software decodes exactly as before (drain_draw) and always answers 0.  wait_ms > 0 is the
 * EOS drain (the hardware decoder needs time to emit its last buffered frames). */
static int drain_video(struct playback *p, struct renderer *r, int *have_t0,
                       struct timespec *t0, int wait_ms) {
  if (!p->use_hw) {
    drain_draw(p, r, have_t0, t0);
    return 0;
  }
  for (;;) {
    struct hw_play_frame hf;
    int rr = hw_play_recv(p->hw, &hf, wait_ms);
    if (rr == 1) {
      draw_frame_hw(p, r, &hf, have_t0, t0);
      wait_ms = 0;
      continue;
    }
    if (rr == 0)
      return 0;
    if (rr == 2)
      return 2;
    return -1;
  }
}

/* Mid-play hardware failure: tear the hardware decoder down and continue on software, which
 * was opened at prepare and has been idle.  The container and the audio clock restart at the
 * nearest keyframe before `target_us` — a short replay of that GOP, never a frozen picture. */
static void hw_fallback_to_soft(struct playback *p, long long target_us, int *have_t0) {
  OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
               "playback: hardware decode failed — falling back to software at %{public}lld us",
               target_us);
  if (p->hw) {
    hw_play_close(p->hw);
    p->hw = NULL;
  }
  p->use_hw = 0;
  p->hw_have_last = 0;
  if (seek_container(p, target_us) >= 0) {
    avcodec_flush_buffers(p->avctx);
    if (p->audio)
      audio_flush(p->audio);
    *have_t0 = 0;
    p->resync_grace_until_us = mono_us() + RESYNC_GRACE_US;
  }
  playback_emit_event("decode-fallback", 0, "", 0, 0, p->handle);
}

/* Feed one video packet to the decoder and draw what comes out (the hardware or software path).
 * Extracted from the demux loop so the startup pre-roll below can replay queued packets through
 * the exact same path. */
static void feed_video(struct playback *p, struct renderer *r, AVPacket *pkt,
                       int *have_t0, struct timespec *t0) {
  if (p->use_hw) {
    long long fb_target = p->last_drawn_pts > 0 ? p->last_drawn_pts : 0;
    if (hw_play_send(p->hw, pkt) != 0 || drain_video(p, r, have_t0, t0, 0) < 0)
      hw_fallback_to_soft(p, fb_target, have_t0);
  } else if (avcodec_send_packet(p->avctx, pkt) == 0) {
    drain_draw(p, r, have_t0, t0);
  }
}

/* Flush the video decoder (hardware or software) for a seek / restart.  A hardware flush that
 * fails drops the session to software right here; the caller then flushes the software path. */
static void video_flush(struct playback *p, int *have_t0) {
  if (p->use_hw) {
    p->hw_have_last = 0;
    if (hw_play_flush(p->hw) != 0) {
      OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                   "playback: hardware flush failed — switching to software");
      hw_play_close(p->hw);
      p->hw = NULL;
      p->use_hw = 0;
      playback_emit_event("decode-fallback", 0, "", 0, 0, p->handle);
    }
  }
  if (!p->use_hw)
    avcodec_flush_buffers(p->avctx);
  *have_t0 = 0;
}

/* The container seek both restart paths share.  hls_read_seek indexes
 * s->streams[stream_index] — the container-level -1 is OUT OF RANGE for the HLS master (mov
 * handles -1; HLS does not — measured 2026-11-01: the seek executed, reported success, and
 * silently did nothing), so HLS seeks through the first real stream with the timestamp still
 * in AV_TIME_BASE µs (hls_read_seek rescales it). */
static int seek_container(struct playback *p, long long target_us) {
  if (p->src.fmt->iformat && strcmp(p->src.fmt->iformat->name, "hls") == 0 &&
      p->src.fmt->nb_streams > 0) {
    int64_t ts = av_rescale_q(target_us, (AVRational){ 1, 1000000 },
                              p->src.fmt->streams[0]->time_base);
    return avformat_seek_file(p->src.fmt, 0, ts, ts, ts, AVSEEK_FLAG_BACKWARD);
  }
  return av_seek_frame(p->src.fmt, -1, target_us, AVSEEK_FLAG_BACKWARD);
}

/* D3 supplement (2026-12-24): land on the first CLEAN keyframe at/after target_us and restart
 * BOTH halves there.  A fuzzy seek (mpegts over FTP lands ~1 GOP before the target, half of
 * it non-key packets that the decoder can only answer with "Could not find ref with POC"
 * errors) plus an audio clock that anchors on the first packet after the target leaves the
 * picture permanently behind on a slow decoder: measured on the LG 4K60 demo (2026-12-24,
 * emulator): the seek's 3 s window drew 0 frames.  Scanning to the next keyframe (at most
 * RESYNC_SCAN_MAX_PKTS packets) and flushing audio the moment it is in hand anchors the
 * clock on the first audio frame read AFTER that keyframe — one media time for both halves —
 * and the grace window (RESYNC_GRACE_US / RESYNC_GRACE_BUDGET_US) covers decoder priming.
 * Returns 1 = keyframe found, flushed and handed to the decoder (key_us_out set); 0 = no
 * such keyframe (single-keyframe clip, EOF, or a user seek superseded the scan — the demuxer
 * is left wherever the scan stopped and the caller decides); -1 = the seek itself failed. */
static int seek_clean_keyframe(struct playback *p, struct renderer *r, AVPacket *pkt,
                               long long target_us, int *have_t0, struct timespec *t0,
                               long long *key_us_out) {
  if (seek_container(p, target_us) < 0)
    return -1;
  if (p->use_hw)
    video_flush(p, have_t0);
  else
    avcodec_flush_buffers(p->avctx);
  if (p->sub_avctx)
    avcodec_flush_buffers(p->sub_avctx);
  for (int n = 0; n < RESYNC_SCAN_MAX_PKTS; n++) {
    if (p->stop || p->seek_us >= 0)
      break;
    if (av_read_frame(p->src.fmt, pkt) < 0)
      break;
    if (pkt->stream_index == p->stream_index) {
      long long pts_us = pkt->pts == AV_NOPTS_VALUE ? -1
          : (long long)av_rescale_q(pkt->pts, p->tb, (AVRational){ 1, 1000000 });
      if ((pkt->flags & AV_PKT_FLAG_KEY) && pts_us >= target_us) {
        if (p->audio)
          audio_flush(p->audio);   /* the clock restarts with the picture, at pts_us */
        if (p->sub_avctx)
          playback_emit_event("subtitle-clear", 0, "", 0, 0, p->handle);
        *have_t0 = 0;
        p->resync_grace_until_us = mono_us() + RESYNC_GRACE_US;   /* decoder priming */
        if (key_us_out)
          *key_us_out = pts_us;
        if (p->use_hw) {
          if (hw_play_send(p->hw, pkt) == 0) {
            if (drain_video(p, r, have_t0, t0, 0) < 0)
              hw_fallback_to_soft(p, pts_us, have_t0);
          } else {
            hw_fallback_to_soft(p, pts_us, have_t0);
          }
        } else if (avcodec_send_packet(p->avctx, pkt) == 0) {
          drain_draw(p, r, have_t0, t0);
        }
        av_packet_unref(pkt);
        return 1;
      }
    }
    av_packet_unref(pkt);
  }
  return 0;
}

static void *playback_thread(void *opaque) {
  struct playback *p = (struct playback *)opaque;
  struct renderer *r = p->r ? p->r : xcomp_renderer();   /* task 4.1: the instance's own; the
                                                           * legacy default falls back to slot 0 */
  AVPacket *pkt = NULL;
  int have_t0 = 0;
  struct timespec t0;
  /* HLS startup pre-roll (2026-12-26): the HLS fMP4 demuxer emits a whole segment's VIDEO
   * packets before its AUDIO (measured: golden.m3u8 reads 0,2,0,2,… video-only for ~2.4 s, then
   * audio).  Drawing video inline paces it at real time, so the first audio packet — and thus
   * the audio clock's anchor — lands a segment-duration late: the renderer runs silence from
   * play, anchors media-0 at its ~2 s position, and the reported clock reads ~0 at wall 3 s
   * (the hls_full_pipeline_like_local "clock only advanced ~36 ms" legacy fail).  Fix: until the
   * first audio packet is pushed, QUEUE video packets here without drawing so the demux races
   * to audio; then replay them paced.  Audio anchors near play-start, clock tracks wall time,
   * A/V stays in sync.  Bounded by VPEND_CAP so a stream that never yields audio falls back to
   * the ordinary inline (monotonic-paced) path instead of growing without limit. */
  struct vpend_node { AVPacket *pkt; struct vpend_node *next; } *vpend_head = NULL, *vpend_tail = NULL;
  int vpend_count = 0;
  int audio_prerolled = p->audio ? 0 : 1;   /* no audio stream -> nothing to pre-roll for */
#define VPEND_CAP 512

  /* Task 2.7: no renderer is legal now — headless playback (the state machine's tests run in
   * a process with no XComponent; draw becomes a no-op, pacing stays honest). */

  /* Lifecycle scenario one: play before the surface is ready is legal — wait for the window.
   * (The demo page's onLoad registers and attaches before any Play, so this wait is normally
   * instant; it exists because the spec says it must.) */
  if (r) {
    while (!p->stop && !renderer_has_window(r))
      usleep(100000);
    if (p->stop)
      goto out;
  }

  pkt = av_packet_alloc();
  if (!pkt)
    goto out;

  while (!p->stop) {
    int ret;
    /* Task 2.7's pause, the demux side: stop reading while paused.  What is already queued
     * drains to the audio thread and parks there (the ring is full, the callback is paused —
     * audio.h); nothing is lost, everything freezes, resume unfreezes in order. */
    while (!p->stop && p->paused) {
      redraw_last(p, r);
      usleep(50000);
    }
    if (p->stop)
      break;
    {
      /* Task 1.3: audio is the hardware truth; the video clock is the fallback.  A clock that
       * has not spoken yet (-1 — the emulator's audio clock floor, or a video-only source
       * before the first draw) must not drag the state backwards: the survived position is the
       * anchor the recycle resume reads. */
      long long live = p->audio ? audio_clock_us(p->audio) : -1;
      if (live < 0)
        live = p->last_drawn_pts;
      if (live >= 0)
        p->survived_position_us = live;
    }
    if (p->seek_us >= 0) {
      /* Task 3.2's seek, performed HERE — the demuxer belongs to this thread (playback.h).
       * Container-level (stream_index -1): the timestamp is AV_TIME_BASE µs directly.
       * BACKWARD: a player lands on the keyframe at/before the target and the decoder drops
       * to the exact point — the subtitle module's no-BACKWARD choice was the reference
       * CLI's input-seek semantics, not this decision. */
      long long target = p->seek_us;
      p->seek_us = -1;
      /* A seek supersedes the startup pre-roll: drop any queued pre-seek video packets (they
       * belong to the old position) and continue inline from the seek landing. */
      if (!audio_prerolled) {
        audio_prerolled = 1;
        while (vpend_head) {
          struct vpend_node *n = vpend_head;
          vpend_head = n->next;
          av_packet_free(&n->pkt);
          free(n);
        }
        vpend_tail = NULL;
        vpend_count = 0;
      }
      /* Task 5.3: the landing log — the seek is a request pattern, so without this the whole
       * path is silent and a silent failure is indistinguishable from a silent success (the
       * 5.3 ladder caught exactly that on the emulator 2026-11-01). */
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "seek: performing %{public}lld us (inst %{public}d)", target, p->handle);
      int sr = seek_container(p, target);
      if (sr >= 0) {
        /* The pre-seek episode is over: keep its skip and the flushed decoder restarts on a
         * stream it is told to throw pictures away from — measured on the LG 4K60 demo
         * (2026-12-23, DEL-AL20): drawn 177 -> 177 over 3 s after the seek, all late.
         * A seek is a fresh pacing episode, so restore normal decode and give the state
         * machine its ordinary exit edge. */
        if (p->degrade_level > 0) {
          p->degrade_level = 0;
          p->avctx->skip_frame = AVDISCARD_DEFAULT;
          p->avctx->skip_loop_filter = AVDISCARD_DEFAULT;
          p->late_run_start_us = 0;
          p->late_run_drops = 0;
          p->ontime_run_start_us = 0;
          p->ontime_run_drawn = 0;
          OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "decode degraded: cleared by seek");
          playback_emit_event("recovered", 0, "", 0, 0, p->handle);
        }
        p->resync_request_us = -1;          /* a user seek supersedes a pending lag resync */
        have_t0 = 0;
        /* D3 supplement: land on the next clean keyframe with audio aligned to it (the
         * helper flushes both halves there and arms the priming grace); measured 2026-12-24
         * on the LG 4K60 demo: a plain BACKWARD seek leaves the picture half a GOP + priming
         * behind the audio clock, and on a slow decoder it never catches up (0 frames drawn
         * in the 3 s post-seek window). */
        long long key_us = -1;
        int landed = seek_clean_keyframe(p, r, pkt, target, &have_t0, &t0, &key_us);
        if (landed == 1) {
          OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                       "seek: %{public}lld us landed on clean keyframe %{public}lld us",
                       target, key_us);
        } else if (landed == 0 && !p->stop && p->seek_us < 0) {
          /* No clean keyframe at/after the target (a single-keyframe clip, or the scan hit
           * the end of the file): the old plain restart at the target — the decoder drops
           * forward to the target itself. */
          if (seek_container(p, target) >= 0) {
            video_flush(p, &have_t0);
            if (p->audio)
              audio_flush(p->audio);            /* the audio half runs its own flush contract */
            if (p->sub_avctx) {
              avcodec_flush_buffers(p->sub_avctx);
              playback_emit_event("subtitle-clear", 0, "", 0, 0, p->handle);  /* 不残留 (the spec) */
            }
            have_t0 = 0;                        /* pacing re-anchors on the first frame after */
            p->resync_grace_until_us = mono_us() + RESYNC_GRACE_US;   /* decoder priming */
          }
          OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                       "seek: %{public}lld us — no clean keyframe at/after the target, plain restart",
                       target);
        }
        /* landed == 0 with a newer seek pending: that seek runs on the next iteration. */
      } else {
        OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                     "seek: av_seek_frame FAILED for %{public}lld us (si -1) -> %{public}d",
                     target, sr);
      }
    }
    if (p->resync_request_us >= 0) {
      /* D3 supplement (2026-12-24): lag resync — sustained lag outlived the degraded skip (or
       * the stream is all reference pictures, so the skip had nothing to shed).  Jump forward
       * to the next clean keyframe at/after the clock and restart BOTH halves there: audio is
       * flushed the moment the keyframe is in hand, so its clock anchors on the first frame
       * read after that point and video starts from the same keyframe.  One media time for
       * both, the picture keeps advancing instead of being dropped late forever. */
      long long target = p->resync_request_us;
      p->resync_request_us = -1;
      int dropped = p->late_run_drops;
      long long late_us = p->last_late_us;
      long long key_us = -1;
      p->last_resync_mono_us = mono_us();
      int landed = seek_clean_keyframe(p, r, pkt, target, &have_t0, &t0, &key_us);
      if (landed == 1) {
        p->resync_count++;
        p->late_run_start_us = 0;
        p->late_run_drops = 0;
        p->ontime_run_start_us = 0;
        p->ontime_run_drawn = 0;
        OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                     "decode resync: %{public}lld -> keyframe %{public}lld us (late %{public}lld us, %{public}d drops)",
                     target, key_us, late_us, dropped);
      } else if (landed == 0 && !p->stop && p->seek_us < 0) {
        /* No clean keyframe ahead (a single-keyframe clip) or a dead scan: put the demuxer
         * and the decoders back at the request and continue as an ordinary restart — a
         * failed jump must never lose the loop's place. */
        if (seek_container(p, target) >= 0) {
          video_flush(p, &have_t0);
          if (p->audio)
            audio_flush(p->audio);
          have_t0 = 0;
          p->resync_grace_until_us = mono_us() + RESYNC_GRACE_US;   /* decoder priming */
        }
        p->late_run_start_us = 0;
        p->late_run_drops = 0;
        OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                     "decode resync: no keyframe at/after %{public}lld us — fell back to a plain restart",
                     target);
      }
    }
    if (p->track_req >= 0) {
      /* Task 3.3's track switch, performed HERE — the demuxer belongs to this thread (the seek
       * pattern above).  This thread reads the new stream's params, moves the ROUTING (the
       * push below follows audio_index), and hands the params to audio_select_track, which
       * runs the decoder half on the audio thread (audio.h). */
      int idx = p->track_req;
      p->track_req = -1;
      if (p->audio && idx >= 0 && (unsigned int)idx < p->src.fmt->nb_streams) {
        AVStream *st = p->src.fmt->streams[idx];
        if (st->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) {
          p->audio_index = idx;
          OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "track switch: routing -> %{public}d", idx);
          audio_select_track(p->audio, st->codecpar, st->time_base.num, st->time_base.den);
        }
      }
    }
    if (p->sub_req != -1) {
      /* Task 3.6's subtitle switch — the track_req pattern above.  The decoder opens HERE on
       * this thread (the demuxer's owner); the routing below follows sub_index.  The clear
       * edge is the spec's 字幕立即来自新轨: the display drops what it shows the moment the
       * switch lands, and events from here on come from the new track. */
      int idx = p->sub_req;
      p->sub_req = -1;
      if (p->sub_avctx)
        avcodec_free_context(&p->sub_avctx);
      p->sub_index = -1;
      if (idx >= 0 && idx < (int)p->src.fmt->nb_streams) {
        AVStream *st = p->src.fmt->streams[idx];
        const AVCodec *dec = avcodec_find_decoder(st->codecpar->codec_id);
        if (st->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE && dec) {
          p->sub_avctx = avcodec_alloc_context3(dec);
          if (p->sub_avctx) {
            if (avcodec_parameters_to_context(p->sub_avctx, st->codecpar) >= 0) {
              p->sub_avctx->time_base = st->time_base;    /* subtitles.c's measured rule:
                                                           * without BOTH bases the decoder
                                                           * hands back pts = NOPTS */
              p->sub_avctx->pkt_timebase = st->time_base;
              if (avcodec_open2(p->sub_avctx, dec, NULL) >= 0)
                p->sub_index = idx;
            }
            if (p->sub_index != idx)
              avcodec_free_context(&p->sub_avctx);
          }
        }
      }
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "subtitle switch: routing -> %{public}d", p->sub_index);
      playback_emit_event("subtitle-clear", 0, "", 0, 0, p->handle);
    }
    ret = av_read_frame(p->src.fmt, pkt);
    if (ret == AVERROR_EOF)
      break;
    if (ret < 0)
      break;
    if (p->audio && pkt->stream_index == p->audio_index) {
      while (audio_push(p->audio, pkt) != 0 && !p->stop)
        usleep(20000);            /* back-pressure: the queue is full — slow the read (audio.h) */
      if (p->stop) {
        av_packet_unref(pkt);
        break;
      }
      if (!audio_prerolled) {
        /* First audio packet is in hand: the clock anchors on it within a frame.  Replay the
         * video packets queued during the pre-roll, paced, then resume ordinary inline draw. */
        audio_prerolled = 1;
        while (vpend_head) {
          struct vpend_node *n = vpend_head;
          vpend_head = n->next;
          feed_video(p, r, n->pkt, &have_t0, &t0);
          av_packet_free(&n->pkt);
          free(n);
        }
        vpend_tail = NULL;
        vpend_count = 0;
      }
    }
    if (p->sub_avctx && pkt->stream_index == p->sub_index) {
      /* Task 3.6: decode the subtitle packet HERE (the loop owns the demuxer and this
       * decoder); the event goes to ArkTS through the bridge (D7's tsfn — the loop thread is
       * a native thread, exactly what the tsfn was built for).  The packet falls through to
       * the unref below; the audio/video blocks above skip it by index. */
      AVSubtitle sub;
      int got = 0;
      memset(&sub, 0, sizeof sub);
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "subtitle packet: pts %{public}lld", (long long)pkt->pts);
      if (avcodec_decode_subtitle2(p->sub_avctx, &sub, &got, pkt) >= 0 && got) {
        long long s = 0, e = 0;
        char text[SUB_TEXT_MAX];
        if (subtitles_event_from_packet(pkt, &sub,
                p->src.fmt->streams[p->sub_index]->time_base,
                &s, &e, text, sizeof text))
          playback_emit_event("subtitle", 0, text, s, e, p->handle);
        avsubtitle_free(&sub);
      }
    }
    if (pkt->stream_index == p->stream_index) {
      if (!audio_prerolled && vpend_count < VPEND_CAP) {
        /* Pre-roll: queue this video packet without drawing so the demux can race ahead to the
         * first audio packet (see the vpend note above).  The packet is replayed paced once
         * audio arrives. */
        struct vpend_node *n = malloc(sizeof(*n));
        if (n) {
          n->pkt = av_packet_alloc();
          n->next = NULL;
          if (n->pkt && av_packet_ref(n->pkt, pkt) >= 0) {
            if (vpend_tail)
              vpend_tail->next = n;
            else
              vpend_head = n;
            vpend_tail = n;
            vpend_count++;
          } else {
            if (n->pkt)
              av_packet_free(&n->pkt);
            free(n);
            audio_prerolled = 1;   /* alloc failed — fall back to inline draw, never lose frames */
            feed_video(p, r, pkt, &have_t0, &t0);
          }
        } else {
          audio_prerolled = 1;
          feed_video(p, r, pkt, &have_t0, &t0);
        }
      } else {
        if (!audio_prerolled) {
          /* VPEND_CAP reached without any audio packet (a stream that yields no audio): stop
           * pre-rolling, replay what queued, and continue inline (monotonic-paced). */
          audio_prerolled = 1;
          while (vpend_head) {
            struct vpend_node *n = vpend_head;
            vpend_head = n->next;
            feed_video(p, r, n->pkt, &have_t0, &t0);
            av_packet_free(&n->pkt);
            free(n);
          }
          vpend_tail = NULL;
          vpend_count = 0;
        }
        feed_video(p, r, pkt, &have_t0, &t0);
      }
    }
    av_packet_unref(pkt);
  }

  /* EOF reached while still pre-rolling (the stream yielded no audio packet at all): replay the
   * queued video packets so no frames are lost, then fall through to the ordinary decoder flush. */
  if (!audio_prerolled) {
    audio_prerolled = 1;
    while (vpend_head) {
      struct vpend_node *n = vpend_head;
      vpend_head = n->next;
      if (!p->stop)
        feed_video(p, r, n->pkt, &have_t0, &t0);
      av_packet_free(&n->pkt);
      free(n);
    }
    vpend_tail = NULL;
    vpend_count = 0;
  }

  /* Flush, then hold: the last frame stays on screen until Stop — the demo's screenshot is of a
   * held picture, and the state machine (2.7) is what formalizes "completed". */
  if (!p->stop) {
    if (p->use_hw) {
      if (hw_play_eos(p->hw) == 0) {
        while (!p->stop && drain_video(p, r, &have_t0, &t0, 50) == 0)
          ;   /* drain to EOS (2) or a decoder error (treated as end of stream) */
      }
    } else if (avcodec_send_packet(p->avctx, NULL) >= 0) {
      drain_draw(p, r, &have_t0, &t0);
    }
  }
  if (!p->stop && p->audio)
    audio_drain(p->audio);   /* flush Sonic, run the ring dry (bounded: the ring is 2 s) */
  /* Task 2.7: the completed edge — the state machine's ArkTS side owns the transition, native
   * just reports (D9).  Fired after the drain so the event means "the last sample has played",
   * not "the last packet was read".  The hold below keeps the last frame on screen until stop,
   * which is what the UI layer's replay entry screenshots. */
  if (!p->stop && g_event_cb)
    g_event_cb("completed", 0, "", 0, 0, p->handle);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "playback: EOF, holding until stop");
  while (!p->stop) {
    redraw_last(p, r);
    usleep(100000);
  }

out:
  while (vpend_head) {            /* defensive: free any pre-roll packets left on an early exit */
    struct vpend_node *n = vpend_head;
    vpend_head = n->next;
    av_packet_free(&n->pkt);
    free(n);
  }
  if (r)
    renderer_release_egl(r);   /* Every playback owns its EGL session, the demo's slot-0
                                * fallback included: the window surface's buffer queue belongs to
                                * the thread that created it, and a surface rebuilt on a later
                                * thread swaps "successfully" but never reaches the compositor —
                                * the second play was black (measured 2026-12-02).  Released here,
                                * on the thread that made the context current, the next play's
                                * gl_init builds a fresh session on its own thread. */
  av_packet_free(&pkt);
  return NULL;
}

/* Task 2.7's prepare — open everything, flow nothing (the idle -> prepared edge).  The
 * software decoder is the emulator's only path (the goldens' yuv420p is what the render layer
 * eats); the hardware path's buffers are not app-addressable here — pinned in
 * HwDecode.test.ets.  No renderer required at this edge: headless prepare is the test shape. */
/* The shared body.  `p` is already allocated (the legacy path allocates its default instance;
 * the registry path's create did).  On failure the core closes what it opened and leaves the
 * struct alone — the caller decides whether the struct dies (legacy) or lives (registry). */
static int prepare_core(struct playback *p, const char *url, int stream_index,
                        const struct demux_media_options *mo, char *err, size_t errlen) {
  const AVStream *st;
  const AVCodec *codec;
  int ret;

  err[0] = '\0';
  if (!url || !url[0]) {
    snprintf(err, errlen, "no url given");
    return -1;
  }
  if (demux_open_cancellable_opts(url, mo, &p->src, &p->cancel_prepare, err, errlen) != 0) {
    return -1;   /* task 6.3b: the open was abandonable — a stop() mid-open lands here */
  }
  if (stream_index < 0 || (unsigned int)stream_index >= p->src.fmt->nb_streams) {
    snprintf(err, errlen, "no stream %d", stream_index);
    goto fail_src;
  }
  st = p->src.fmt->streams[stream_index];
  p->stream_index = stream_index;
  p->tb = st->time_base;
  if (st->codecpar->codec_type != AVMEDIA_TYPE_VIDEO) {
    snprintf(err, errlen, "stream %d is not video", stream_index);
    goto fail_src;
  }

  codec = avcodec_find_decoder(st->codecpar->codec_id);
  if (!codec) {
    snprintf(err, errlen, "no decoder for codec id %d", (int)st->codecpar->codec_id);
    goto fail_src;
  }
  p->avctx = avcodec_alloc_context3(codec);
  if (!p->avctx) {
    snprintf(err, errlen, "out of memory");
    goto fail_src;
  }
  if ((ret = avcodec_parameters_to_context(p->avctx, st->codecpar)) < 0) {
    snprintf(err, errlen, "decoder open failed (%d)", ret);
    goto fail_src;
  }
  /* D1: bounded frame threading before open — FFmpeg's default is 1, which cannot carry
   * 4K60 HEVC (video_threads.h has the measured trend).  Same helper as decode.c. */
  video_threads_apply(p->avctx, codec);
  if ((ret = avcodec_open2(p->avctx, codec, NULL)) < 0) {
    snprintf(err, errlen, "decoder open failed (%d)", ret);
    goto fail_src;
  }
  p->frame = av_frame_alloc();
  if (!p->frame) {
    snprintf(err, errlen, "out of memory");
    goto fail_src;
  }

  /* Hardware decode main path (hw_backend.h): the software decoder above stays open as the
   * fallback; the hardware session is created only for streams it can actually take (H.264 /
   * H.265 4:2:0, and never when the RGB fallback hook was asked for).  Any failure here —
   * package absent, create/start refused — leaves use_hw 0 and the software path untouched.
   * hw_pref is the user's hardwareDecode preference (playback_set_hw_decode): 0 forces software
   * even for an eligible stream; 1 (the default) keeps the auto main path. */
  p->hw = NULL;
  p->use_hw = 0;
  p->hw_have_last = 0;
  if (p->hw_pref && !p->force_fallback && hw_play_eligible(st) && hw_play_open(&p->hw, st) == 0) {
    p->use_hw = 1;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback: video decode -> hardware (%{public}s, inst %{public}d)",
                 p->src.fmt->iformat ? p->src.fmt->iformat->name : "?", p->handle);
  } else {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback: video decode -> software (inst %{public}d)", p->handle);
  }

  /* Task 2.6: the audio stream — first audio stream wins (track selection is 3.3's; the
   * enumeration the spec wants already lives in the demux layer).  Best-effort: a decoder
   * that will not open costs us sound, not the picture.  Created, not started — the start
   * is playback_play's (the 2.7 split; audio.h). */
  p->audio_index = -1;
  for (unsigned int i = 0; i < p->src.fmt->nb_streams; i++) {
    const AVStream *as = p->src.fmt->streams[i];
    if (as->codecpar->codec_type != AVMEDIA_TYPE_AUDIO)
      continue;
    p->audio_index = (int)i;
    p->audio = audio_open(as->codecpar, as->time_base.num, as->time_base.den, p->handle, err, errlen);
    if (!p->audio) {
      OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                   "playback: audio open failed (%{public}s) — video-only this session", err);
      err[0] = '\0';   /* the prepare still succeeds — the log line was the point */
    } else {
      /* The instance's volume (the survival list: set before prepare, or kept across unbind)
       * rides into the new audio path; with no gesture yet this is the 1.0 default. */
      audio_set_volume(p->audio, p->volume);
    }
    break;
  }

  /* Task 5.5: the shot hook rides the renderer this instance will draw through (the same
   * resolve draw_frame uses; headless has none — the verb answers an error there). */
  {
    struct renderer *rr = p->r ? p->r : xcomp_renderer();
    if (rr)
      renderer_set_shot_hook(rr, shot_answer, p);
  }
  /* Task 1.3: the survival state belongs to a SOURCE, not to the instance — preparing a
   * different URL starts over (position 0, no recycle resume).  Same URL keeps both: the
   * instance outlives its surface, not its stream. */
  if (!p->url || strcmp(p->url, url) != 0) {
    p->survived_position_us = 0;
    p->resume_on_play = 0;
    free(p->url);
    p->url = strdup(url);
  }
  p->last_drawn_pts = -1;   /* no frame of THIS session drawn yet — play_core re-seeds it on a
                             * recycle resume (task 1.3); status keeps reading the field */
  p->prepared = 1;
  /* Task 6.3b: the async default path allocated this struct before opening (it had to — the
   * opening thread needs something to write into and an instance number to report).  Success
   * is what makes it THE default. */
  if (p->default_slot) {
    g_pb = p;
    g_default_pending = NULL;   /* task 6.3b: the pending marker dies the moment the open lands —
                                 * a second async default prepare must not read it as "still live" */
  }
  {
    /* Task 5.3: what gets logged is the redacted form.  A caller that still puts the password
     * in the URL is not punished for it by finding it in hilog. */
    char safe[512];
    demux_redact_url(url, safe, sizeof safe);
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "playback: prepared %{public}s[%{public}d]",
                 safe, stream_index);
  }
  return 0;

fail_src:
  if (p->hw) {
    hw_play_close(p->hw);
    p->hw = NULL;
  }
  p->use_hw = 0;
  p->hw_have_last = 0;
  free(p->hw_copy);
  p->hw_copy = NULL;
  p->hw_copy_cap = 0;
  if (p->frame)
    av_frame_free(&p->frame);
  if (p->last_frame)
    av_frame_free(&p->last_frame);
  p->redraw_left = 0;
  if (p->avctx)
    avcodec_free_context(&p->avctx);
  demux_close(&p->src);
  return -1;
}

int playback_prepare(const char *url, int stream_index,
                    const struct demux_media_options *mo, char *err, size_t errlen) {
  struct playback *p;
  int ret;

  if (g_pb) {
    snprintf(err, errlen, "playback already running (the DEFAULT instance is single — the multi-instance path is createInstance, task 4.1)");
    return -1;
  }
  p = calloc(1, sizeof *p);
  if (!p) {
    snprintf(err, errlen, "out of memory");
    return -1;
  }
  init_defaults(p);
  p->render_flip = g_pending_flip;   /* asked for before the default instance existed */
  p->hw_pref = g_pending_hw_pref;    /* the default slot is re-allocated per open — carry the choice */
  ret = prepare_core(p, url, stream_index, mo, err, errlen);
  if (ret != 0) {
    free(p);
    return -1;
  }
  g_pb = p;   /* handle 0 — the legacy entry points' default */
  return 0;
}

int playback_prepare_h(int handle, const char *url, int stream_index,
                      const struct demux_media_options *mo, char *err, size_t errlen) {
  struct playback *p = resolve(handle);

  if (!p || p == g_pb) {
    snprintf(err, errlen, "prepare_h: no such registry instance");
    return -1;
  }
  return prepare_core(p, url, stream_index, mo, err, errlen);   /* the struct lives through failure */
}

/* ---- task 6.3b: the open, off the caller's thread ---- */

/* The opened-but-never-played teardown: what stop_core frees, minus the join and the position
 * freeze — there is no loop and no clock yet.  The opening thread owns this call. */
static void release_source(struct playback *p) {
  if (p->audio) {
    audio_close(p->audio);
    p->audio = NULL;
  }
  if (p->hw) {
    hw_play_close(p->hw);
    p->hw = NULL;
  }
  p->use_hw = 0;
  p->hw_have_last = 0;
  free(p->hw_copy);
  p->hw_copy = NULL;
  p->hw_copy_cap = 0;
  if (p->sub_avctx)
    avcodec_free_context(&p->sub_avctx);
  if (p->frame)
    av_frame_free(&p->frame);
  if (p->last_frame)
    av_frame_free(&p->last_frame);
  p->redraw_left = 0;
  if (p->avctx)
    avcodec_free_context(&p->avctx);
  demux_close(&p->src);
  p->prepared = 0;
}

struct prep_job {
  struct playback *p;
  char *url;
  int stream_index;
  /* Task 5.3: the job OWNS these — the caller's strings die with its stack frame, and this
   * struct outlives it on the opening thread.  Empty when nothing was injected. */
  struct demux_media_options mo;
  char *user;
  char *password;
  char *known_hosts;
};

/* The opening thread.  Everything it touches is the instance the caller is not allowed to touch
 * while `preparing` is set (playback.h states the rules); the ArkTS side reacts to the event.
 *
 * Two races are handled here, not left to timing:
 *   - a stop()/unbind() that arrived DURING the open: `cancel_prepare` cuts the open short via
 *     demux's interrupt callback; a stop() that lost the race (the open had just succeeded) is
 *     caught by the second check below, and the freshly-opened source is released before the
 *     error event — a cancelled open never leaves an instance holding a demuxer.
 *   - the async DEFAULT path: the struct was allocated before the open, so a failure frees it
 *     here and reports through a handle captured before the free. */
static void *prepare_thread(void *arg) {
  struct prep_job *j = (struct prep_job *)arg;
  struct playback *p = j->p;
  char err[256];
  int ret;
  int handle = p->handle;

  memset(err, 0, sizeof err);
  ret = prepare_core(p, j->url, j->stream_index,
                     (j->user || j->password || j->mo.verify_host) ? &j->mo : NULL, err, sizeof err);
  if (ret == 0 && p->cancel_prepare) {
    release_source(p);
    snprintf(err, sizeof err, "open cancelled by the caller");
    ret = -1;
  }
  p->preparing = 0;
  if (ret == 0) {
    char safe[512];
    demux_redact_url(j->url, safe, sizeof safe);
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback: async open ok (inst %{public}d) %{public}s", handle, safe);
    playback_emit_event("prepared", 0, "", 0, 0, handle);
  } else {
    if (p->default_slot) {
      if (g_default_pending == p)
        g_default_pending = NULL;
      if (g_pb == p)
        g_pb = NULL;
      free(p->url);
      free(p);
    }
    OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                 "playback: async open failed (inst %{public}d): %{public}s", handle, err);
    playback_emit_event("error", -1, err, 0, 0, handle);
  }
  free(j->url);
  free(j->user);
  free(j->password);
  free(j->known_hosts);
  free(j);
  return NULL;
}

int playback_prepare_async(int handle, const char *url, int stream_index,
                            const struct demux_media_options *mo, char *err, size_t errlen) {
  struct playback *p;
  struct prep_job *j;
  pthread_t th;

  err[0] = '\0';
  if (!url || !url[0]) {
    snprintf(err, errlen, "no url given");
    return -1;
  }
  if (handle == 0) {
    if (g_default_pending) {
      /* A previous caller's open is still in flight — or stuck — on the default slot.  The slot
       * is single-owner and this prepare wants it: mark the in-flight open cancelled (its worker
       * frees instead of committing when it lands) and drop the marker so we can take the slot.
       * Measured 2026-12-13: a sftp open stuck in ssh_connect held the marker past 45 s and the
       * three tests behind it were refused with "already live". */
      g_default_pending->cancel_prepare = 1;
      g_default_pending = NULL;
    }
    if (g_pb) {
      snprintf(err, errlen, "prepare: the default instance is already live (one owner only)");
      return -1;
    }
    p = calloc(1, sizeof *p);
    if (!p) {
      snprintf(err, errlen, "out of memory");
      return -1;
    }
    p->handle = 0;
    p->default_slot = 1;
    init_defaults(p);
    p->render_flip = g_pending_flip;   /* asked for before the instance existed */
    p->hw_pref = g_pending_hw_pref;    /* the default slot is re-allocated per open — carry the choice */
    g_default_pending = p;
  } else {
    p = resolve(handle);
    if (!p) {
      snprintf(err, errlen, "prepare: no such instance");
      return -1;
    }
  }
  if (p->preparing) {
    snprintf(err, errlen, "prepare: an open is already in flight on this instance");
    goto fail;
  }
  if (p->prepared) {
    snprintf(err, errlen, "prepare: already prepared — stop first");
    goto fail;
  }
  j = (struct prep_job *)calloc(1, sizeof *j);
  if (!j) {
    snprintf(err, errlen, "out of memory");
    goto fail;
  }
  j->url = strdup(url);
  if (!j->url) {
    free(j);
    snprintf(err, errlen, "out of memory");
    goto fail;
  }
  j->p = p;
  j->stream_index = stream_index;
  /* Task 5.3: copy what was injected; the caller's buffers are gone by the time the thread
   * runs, and the password must not outlive the job either — it is freed with it. */
  if (mo) {
    j->mo.verify_host = mo->verify_host;
    if (mo->user && mo->user[0]) {
      j->user = strdup(mo->user);
      if (!j->user) { free(j->url); free(j); snprintf(err, errlen, "out of memory"); goto fail; }
      j->mo.user = j->user;
    }
    if (mo->password && mo->password[0]) {
      j->password = strdup(mo->password);
      if (!j->password) { free(j->url); free(j->user); free(j); snprintf(err, errlen, "out of memory"); goto fail; }
      j->mo.password = j->password;
    }
    /* known_hosts rides the same rule: the caller's path buffer is a NAPI stack frame that is
     * gone by the time the worker runs, so the job must own a copy.  Measured 2026-12-13: the
     * async path dropped it and verify_host_key fell back to $HOME/.ssh/known_hosts (HOME="/"),
     * so a staged knownHosts file was never read — test 15 refused with "not in known_hosts". */
    if (mo->known_hosts && mo->known_hosts[0]) {
      j->known_hosts = strdup(mo->known_hosts);
      if (!j->known_hosts) { free(j->url); free(j->user); free(j->password); free(j); snprintf(err, errlen, "out of memory"); goto fail; }
      j->mo.known_hosts = j->known_hosts;
    }
  }
  p->cancel_prepare = 0;
  p->preparing = 1;
  if (pthread_create(&th, NULL, prepare_thread, j) != 0) {
    p->preparing = 0;
    free(j->url);
    free(j->user);
    free(j->password);
    free(j->known_hosts);
    free(j);
    snprintf(err, errlen, "pthread_create failed");
    goto fail;
  }
  pthread_detach(th);   /* the terminal event is the join: nobody waits on this thread */
  {
    char safe[512];
    demux_redact_url(url, safe, sizeof safe);
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback: async open started (inst %{public}d) %{public}s", handle, safe);
  }
  return 0;

fail:
  if (handle == 0) {
    g_default_pending = NULL;
    free(p);
  }
  return -1;
}

void playback_cancel_prepare(int handle) {
  struct playback *p = (handle == 0) ? g_default_pending : resolve(handle);

  if (!p || !p->preparing)
    return;
  p->cancel_prepare = 1;
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "playback: cancel asked for the open in flight (inst %{public}d)", handle);
}

int playback_is_preparing(int handle) {
  struct playback *p = (handle == 0) ? g_default_pending : resolve(handle);

  return p ? p->preparing : 0;
}

/* Task 2.7's play — the prepared -> playing edge: start the audio path, start the thread.
 * The renderer is optional here (headless); if one exists its mode is whatever
 * playback_set_mode / playback_set_mode_h last set — and since task 4.4 that ask is ALSO the
 * instance's own field (bind re-applies it onto the renderer it creates, so the mode survives
 * the recycle boundary like speed/volume do). */
static int play_core(struct playback *p, char *err, size_t errlen) {
  err[0] = '\0';
  if (!p || !p->prepared) {
    snprintf(err, errlen, "play: nothing prepared");
    return -1;
  }
  if (p->audio && audio_start(p->audio) != 0) {
    OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                 "playback: audio start failed — video-only this session");
    p->audio = NULL;   /* the same best-effort rule as prepare: sound is lost, not picture */
  }
  /* Task 1.3: after a recycle the decode clock is rebuilt AT the survived position — the loop
   * performs the seek on its first iteration (the demuxer belongs to that thread), and the
   * video clock is pre-seeded so status answers the survived position from the first moment,
   * not 0.  The seek also re-anchors pacing (have_t0=0), and pace() rebases its t0 onto the
   * first frame's pts — without that, a resume at 4 s would sleep a 4 s budget. */
  if (p->resume_on_play && p->survived_position_us > 0) {
    p->seek_us = p->survived_position_us;
    p->last_drawn_pts = p->survived_position_us;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback: resuming at the survived position %{public}lld us (inst %{public}d)",
                 p->survived_position_us, p->handle);
  } else {
    p->survived_position_us = 0;   /* a fresh start: the position is zero until a clock speaks
                                    * (a prior stop left its own last value there) */
  }
  p->resume_on_play = 0;
  p->prepared = 0;
  /* Task 1.3: a NEW loop starts here — and it must not inherit the previous session's stop or
   * pause flags.  stop_core and unbind set stop=1 and NOTHING cleared it, so a re-bound
   * instance's thread was born with stop=1 and exited before its first frame: the played-nothing
   * shape the old survival case masked (its position read was the state field, not a clock).
   * paused is the same class: play after a pause-then-stop must not start parked. */
  p->stop = 0;
  p->paused = 0;
  if (pthread_create(&p->th, NULL, playback_thread, p) != 0) {
    p->prepared = 1;
    if (p->audio)
      audio_close(p->audio);
    snprintf(err, errlen, "pthread_create failed");
    return -1;
  }
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "playback: playing stream %{public}d",
               p->stream_index);
  return 0;
}

int playback_play(char *err, size_t errlen) { return play_core(g_pb, err, errlen); }
int playback_play_h(int handle, char *err, size_t errlen) { return play_core(resolve(handle), err, errlen); }

/* 2.4's original entry, kept for the demo: prepare + play.  It keeps the old contract that
 * the surface must be registered first (the demo's onLoad guarantees it); prepare/play
 * themselves are headless-legal for the tests. */
int playback_start(const char *url, int stream_index, int mode, char *err, size_t errlen) {
  struct renderer *r = xcomp_renderer();

  if (!r) {
    snprintf(err, errlen, "no renderer — registerXComponent must run first");
    return -1;
  }
  if (playback_prepare(url, stream_index, NULL, err, errlen) != 0)
    return -1;
  if (g_pb)
    g_pb->mode = mode;   /* task 4.4: the field follows the renderer */
  renderer_set_mode(r, mode);
  return playback_play(err, errlen);
}

/* Task 2.7's pause/resume.  Pause sets the video flag FIRST (stop the video at once), then
 * the renderer (the audio freeze is the backpressure parking the producer — audio.h).
 * Resume releases the renderer FIRST (data starts flowing), then the video flag — the other
 * order would let the video thread race ahead of a still-frozen audio clock and pay for it
 * in dropped frames at the first sample after resume. */
static void pause_core(struct playback *p) {
  if (!p || p->prepared)
    return;   /* nothing playing to pause */
  p->paused = 1;
  if (p->audio)
    audio_pause(p->audio);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "playback: paused");
}

static void resume_core(struct playback *p) {
  if (!p || p->prepared)
    return;
  if (p->audio)
    audio_resume(p->audio);
  p->paused = 0;
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "playback: resumed");
}

void playback_pause(void) { pause_core(g_pb); }
void playback_pause_h(int handle) { pause_core(resolve(handle)); }
void playback_resume(void) { resume_core(g_pb); }
void playback_resume_h(int handle) { resume_core(resolve(handle)); }

void playback_set_mode(int mode) {
  struct renderer *r = xcomp_renderer();
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "playback: set mode %{public}d", mode);
  if (g_pb)
    g_pb->mode = mode;   /* task 4.4: the field follows the renderer — bind re-applies it */
  if (r)
    renderer_set_mode(r, mode);
}

/* Task 4.4 (D-ux7): the per-instance mode verb.  The field is the instance's (it survives
 * unbind — the renderer does not); the renderer gets it now if it exists, and bind re-applies
 * the field if it does not.  The default-slot fallback for the pre-bind edge is the same shape
 * playback_set_render_flip uses (an unbound instance still draws through the default slot —
 * the loop's own fallback — so its mode must reach that renderer too). */
void playback_set_mode_h(int handle, int mode) {
  struct playback *p = resolve(handle);
  struct renderer *r;

  if (!p)
    return;
  p->mode = mode;
  r = p->r ? p->r : xcomp_renderer();
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "playback: set mode %{public}d on instance %{public}d", mode, handle);
  if (r)
    renderer_set_mode(r, mode);
}

/* Task 4.4: the instance's current mode — the host reads it (the demo's aspect entry marks the
 * current selection with it; -1 = no such instance). */
int playback_mode_h(int handle) {
  struct playback *p = resolve(handle);
  return p ? p->mode : -1;
}

/* Tear the resources down; the struct itself survives for a registry instance (the instance
 * lives independently of the surface — D10), and the legacy default frees as it always did. */
static void stop_core(struct playback *p) {
  if (!p)
    return;
  /* Task 6.3b: an open in flight owns the struct.  Ask it to give up and return — the opening
   * thread releases what it opened and answers the terminal event; racing it here is how a
   * demuxer gets closed twice. */
  if (p->preparing) {
    p->cancel_prepare = 1;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback: stop during an open — cancelling (the opener tears down)");
    return;
  }
  p->stop = 1;
  if (p->th)
    pthread_join(p->th, NULL);   /* the loop sees stop and exits — join it, so the frees below
                                  * happen after the thread is gone AND destroy's guard is
                                  * honest: unjoined, p->th stayed set, the registry filled
                                  * after 8 recycles, and the 100-cycle test measured exactly
                                  * that leak (threads 14 -> 2).  The old condition (!prepared)
                                  * was inverted — it joined only when there was no thread. */
  p->th = 0;
  /* Task 1.3: the stop path freezes the position the same way unbind does — but it is NOT a
   * recycle, so resume_on_play stays clear: stop-then-play is a fresh start from zero. */
  {
    long long live = p->audio ? audio_clock_us(p->audio) : -1;
    if (live < 0)
      live = p->last_drawn_pts;
    if (live >= 0)
      p->survived_position_us = live;
  }
  audio_close(p->audio);   /* joins the audio thread, stops the renderer, frees the path */
  p->audio = NULL;
  release_source(p);       /* task 6.3b: the same frees the abandon path uses */
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "playback: stopped");
}

void playback_stop(void) {
  struct playback *p = g_pb;

  if (!p)
    return;
  /* Task 6.3b: the struct belongs to the opening thread until it answers; a cancel is all this
   * call may do.  (It is also only reachable in that window when the async default path is in
   * flight — the sync path never sets preparing.) */
  if (p->preparing) {
    p->cancel_prepare = 1;
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "playback: stop during an open — cancelling (the opener frees)");
    return;
  }
  g_pb = NULL;
  stop_core(p);
  free(p->url);   /* task 1.3: the prepared source's copy */
  free(p->shot_px);
  free(p);   /* the legacy default's lifecycle always ended here */
}

void playback_stop_h(int handle) {
  struct playback *p = resolve(handle);

  if (!p || p == g_pb)
    return;   /* the default instance is not a registry slot */
  stop_core(p);   /* the instance lives on — its settings are the survival boundary */
}

/* Task 2.6: speed in [0.5, 2.0] — the range the settings discussion settled on.  On the
 * audio path it is Sonic's speed/pitch pair (audio.h); on the video-only path the pace
 * division (pace() above).  Safe to call during playback. */
static void set_speed_core(struct playback *p, double speed) {
  if (!p || speed < 0.5 || speed > 2.0)
    return;
  p->speed = speed;
  if (p->audio)
    audio_set_speed(p->audio, speed);
}
void playback_set_speed(double speed) { set_speed_core(g_pb, speed); }
void playback_set_speed_h(int handle, double speed) { set_speed_core(resolve(handle), speed); }

/* Task 5.5: which path is displaying this instance's frames (playback.h). */
int playback_fallback_active(int handle) {
  struct playback *p = resolve(handle);
  return p ? p->fallback_took : 0;
}

/* Task 6.2 test hook (playback.h).  Set from the JS thread before the run; the loop reads it
 * per frame — a plain int is enough for the test's shape (set while idle, read while playing). */
void playback_set_force_fallback(int handle, int on) {
  struct playback *p = resolve(handle);
  if (p)
    p->force_fallback = on;
}

/* fix-4k-hevc-playback D3: the degradation level as observability (0 normal / 1 NONREF).
 * Read-only — the loop owns the transitions; tests poll this alongside the
 * degraded/recovered events so a missed event cannot hide the state. */
int playback_degraded(int handle) {
  struct playback *p = resolve(handle);
  return p ? p->degrade_level : 0;
}

/* fix-4k-hevc-playback: is this instance's video decode on the hardware path (libcyhwdecode,
 * dlopen'd from @cy/harmonyos-hwdecode)?  Read-only observability for the device tests: 1 =
 * the playback loop is drawing hardware frames, 0 = software (absent package, ineligible
 * stream, or a runtime fallback already happened). */
int playback_hw_active(int handle) {
  struct playback *p = resolve(handle);
  return p && p->use_hw && p->hw ? 1 : 0;
}

/* The hardwareDecode preference (playback.h).  Prepare-time: prepare_core reads hw_pref when it
 * decides whether to open the hardware session, so a change lands on the NEXT prepare.  For the
 * legacy default slot (handle 0) the struct is re-allocated per open, so the choice is also kept
 * in g_pending_hw_pref and inherited at birth (the playback_set_render_flip shape); a registry
 * instance keeps its own per-instance field, untouched by other instances' choices. */
void playback_set_hw_decode(int handle, int on) {
  struct playback *p = resolve(handle);
  int v = on ? 1 : 0;

  if (handle == 0)
    g_pending_hw_pref = v;   /* survives the default slot's per-open re-alloc */
  if (p)
    p->hw_pref = v;
}

/* fix-4k-hevc-playback 3.2 test hook (video_threads.h): cap the NEXT video open's frame
 * threads.  0 restores the policy default.  Global, not per-instance — thread_count is an
 * open-time option, and the test sets it while idle (the setForceFallback precedent). */
void playback_set_video_thread_limit_for_test(int limit) {
  g_video_threads_test_cap = limit < 0 ? 0 : limit;
}

/* 2026-12-24 test hook (audio.c's audio_renderer_volume): the volume the audio renderer is
 * actually playing at, [0,1] — -1 when there is no audio path (video-only source) or no
 * renderer.  Reads the framework's own value, not playback.c's stored p->volume, so a
 * "silent by default" regression (renderer at 0.0) is visible to a test. */
float playback_audio_volume_for_test(int handle) {
  struct playback *p = resolve(handle);
  if (!p || !p->audio)
    return -1.0f;
  return audio_renderer_volume(p->audio);
}

/* The V-flip switch (playback.h).  Remembered on the instance — the demo asks before the bind —
 * and pushed onto whichever renderer is (or becomes) the drawer. */
void playback_set_render_flip(int handle, int on) {
  struct playback *p = resolve(handle);
  struct renderer *r = p && p->r ? p->r : xcomp_renderer();

  g_pending_flip = on ? 1 : 0;              /* instances born later inherit it */
  renderer_set_default_flip(g_pending_flip); /* renderers born later inherit it too */
  if (r)
    renderer_set_flip(r, g_pending_flip);
  if (p)
    p->render_flip = g_pending_flip;
}

/* The two clocks, microseconds — the sync measurement reads these (audio.h: audio is the
 * hardware truth; video is the last frame handed to the screen). */
void playback_clocks(long long *audio_us, long long *video_us) {
  struct playback *p = g_pb;

  if (!p) {
    *audio_us = *video_us = -1;
    return;
  }
  *audio_us = p->audio ? audio_clock_us(p->audio) : -1;
  *video_us = p->last_drawn_pts;
}

static void seek_core(struct playback *p, long long target_us) {
  if (p)
    p->seek_us = target_us;   /* the loop performs it — see playback.h */
}
void playback_seek(long long target_us) { seek_core(g_pb, target_us); }
void playback_seek_h(int handle, long long target_us) { seek_core(resolve(handle), target_us); }

/* Task 5.5 (spec render-pipeline 截图) — see playback.h.  The JS side (cyplayer_napi.c)
 * calls this; it sets the request and waits for the loop thread's answer (or its error).
 * The wait is bounded: the loop answers within a frame's pace window; a stopped/headless
 * instance answers an error, not a hang. */
int playback_screenshot(int handle, unsigned char **out, unsigned int *w, unsigned int *h,
                        char *err, size_t errlen) {
  struct playback *p = resolve(handle);

  err[0] = '\0';
  if (!p) {
    snprintf(err, errlen, "screenshot: no such instance");
    return -1;
  }
  if (!p || p->stop) {
    snprintf(err, errlen, "screenshot: no such instance (or stopped — the loop thread answers "
                          "shots, and a stopped instance has no loop)");
    return -1;
  }
  if (!p->th) {
    /* The loop thread answers shots (the request pattern) — and the state machine's `prepared`
     * means "prepared, not yet playing": play_core CLEARS it at pthread_create (line 162's
     * idiom reads p->th as the loop-exists flag).  So the gate is the loop's existence, not
     * prepared: the playing/paused instance answers; a prepared-but-never-played or fresh one
     * has no loop to answer.  Measured 2026-11-02: the old !prepared gate rejected exactly the
     * shape the test drives (play -> pause -> request -> resume -> answer). */
    snprintf(err, errlen, "screenshot: the loop thread is not running (play first — the loop answers shots)");
    return -1;
  }
  /* The verb is async (the .d.ts): the answer arrives on the JS event loop, so a paused
   * instance can answer through the request pattern — the loop answers when it WAKES (the
   * test resumes it; the context and the surface queue are bound to the loop thread, so the
   * JS thread cannot borrow while parked — measured 2026-11-02).  The old synchronous
   * wait-on-paused shape deadlocked the event loop and timed out. */
  pthread_mutex_lock(&p->shot_m);
  free(p->shot_px);
  p->shot_px = NULL;
  p->shot_err[0] = '\0';
  pthread_mutex_unlock(&p->shot_m);
  p->shot_req = 1;   /* the loop answers on the gl thread — the request pattern */

  /* Bounded wait: the loop's frame window is the pace; 40 s covers the slowest honest pace
   * (0.5x) plus scheduling — AND the first real-GPU gl_init (the DEL-AL20's cold driver took
   * ~15.7 s then ~26 s for the first draw across two runs, task 6.2 — the emulator's
   * passthrough never taught this; the window must cover the cold driver's worst run).
   * Poll under the lock — the answer lands there. */
  for (int waited = 0; waited < 40000; waited += 50) {
    pthread_mutex_lock(&p->shot_m);
    if (p->shot_px || p->shot_err[0]) {
      if (p->shot_px) {
        *out = p->shot_px; *w = p->shot_w; *h = p->shot_h;
        p->shot_px = NULL;   /* taken */
        pthread_mutex_unlock(&p->shot_m);
        return 0;
      }
      snprintf(err, errlen, "%s", p->shot_err);
      p->shot_err[0] = '\0';
      pthread_mutex_unlock(&p->shot_m);
      return -1;
    }
    pthread_mutex_unlock(&p->shot_m);
    struct timespec ts = { 0, 50 * 1000 * 1000 };
    nanosleep(&ts, NULL);
  }
  p->shot_req = 0;
  snprintf(err, errlen, "screenshot: the loop did not answer within 40 s");
  return -1;
}

static void set_volume_core(struct playback *p, double vol) {
  if (!p)
    return;
  if (vol < 0.0) vol = 0.0;
  if (vol > 1.0) vol = 1.0;
  p->volume = vol;
  if (p->audio)
    audio_set_volume(p->audio, vol);
}
void playback_set_volume(double vol) { set_volume_core(g_pb, vol); }
void playback_set_volume_h(int handle, double vol) { set_volume_core(resolve(handle), vol); }

static void select_audio_track_core(struct playback *p, int stream_index) {
  if (!p)
    return;
  /* The JS thread sets the flag; the playback thread performs it (the demuxer is its own —
   * the seek pattern, playback.h).  The index is validated in the loop, where nb_streams is
   * read by the thread that owns the format context. */
  p->track_req = stream_index;
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "track switch: requested %{public}d", stream_index);
}
void playback_select_audio_track(int stream_index) { select_audio_track_core(g_pb, stream_index); }
void playback_select_audio_track_h(int handle, int stream_index) { select_audio_track_core(resolve(handle), stream_index); }

/* Task 3.6: the subtitle switch — the same request pattern (the header states it; -2 = off
 * because -1 is the loop's sentinel).  The index is validated in the loop, where nb_streams
 * is read by the thread that owns the format context. */
static void select_subtitle_track_core(struct playback *p, int stream_index) {
  if (!p)
    return;
  p->sub_req = stream_index;
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "subtitle switch: requested %{public}d", stream_index);
}
void playback_select_subtitle_track(int stream_index) { select_subtitle_track_core(g_pb, stream_index); }
void playback_select_subtitle_track_h(int handle, int stream_index) { select_subtitle_track_core(resolve(handle), stream_index); }

static void status_core(struct playback *p, long long *position_us, long long *buffered_us,
                        long long *duration_us) {
  long long audio_us, video_us;

  if (!p) {
    *position_us = *buffered_us = *duration_us = -1;
    return;
  }
  audio_us = p->audio ? audio_clock_us(p->audio) : -1;   /* the clocks' own rule (audio.h) */
  video_us = p->last_drawn_pts;
  *position_us = p->survived_position_us;   /* task 4.2: the field, not the live clock — the
                                             * clocks are mechanism; the field is state (D10) */
  *buffered_us = (p->audio && *position_us >= 0) ? *position_us + audio_buffered_us(p->audio)
                                                 : *position_us;
  *duration_us = p->src.fmt && p->src.fmt->duration != AV_NOPTS_VALUE
               ? p->src.fmt->duration : -1;
}
void playback_status(long long *position_us, long long *buffered_us, long long *duration_us) {
  status_core(g_pb, position_us, buffered_us, duration_us);
}
void playback_status_h(int handle, long long *position_us, long long *buffered_us,
                       long long *duration_us) {
  status_core(resolve(handle), position_us, buffered_us, duration_us);
}

/* Task 4.4 (spec 无静默丢帧): the per-instance sync counters.  The loop thread writes them;
 * JS reads — the house cross-thread pattern (volatile, benign).  -1 = no such instance. */
void playback_counters_h(int handle, long long *drawn, long long *dropped) {
  struct playback *p = resolve(handle);

  if (!p) {
    *drawn = *dropped = -1;
    return;
  }
  *drawn = p->frames_drawn;
  *dropped = p->frames_dropped;
}
