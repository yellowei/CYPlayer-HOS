/*
 * Task 2.4's render layer — D4's main path: EGL + GLES, YUV straight to textures, three
 * adaptation modes (letterbox / crop-fill / stretch), switchable during playback.
 *
 * THE ONE RULE THE SPIKE PAID FOR (measured 2026-10-23, renderprobe, pinned in
 * RenderProbe.test.ets): every GL entry point comes from eglGetProcAddress.  The ones dlsym'd
 * from libGLESv2 answer calls and rasterize nothing on the emulator; the proc-address path is
 * the canonical one for ES2 and the only one that works.  EGL itself is linked normally — its
 * runtime lib is real (the probe walked it end-to-end to a green pixel).
 *
 * THREADS: EGL calls live on the playback thread (contexts are thread-bound).  The XComponent
 * callbacks fire on ArkUI's threads and only set flags/pointers under this struct's mutex —
 * attach stores the window, the playback thread creates the EGL surface when it next draws.
 * That is also the lifecycle contract's first scenario: play before the surface is ready is
 * legal; rendering starts when it arrives.
 *
 * Modes are a uniform scale on a centered fullscreen quad — letterbox = min(W/w, H/h),
 * crop-fill = max, stretch = anisotropic.  The YUV→RGB matrix follows the FRAME's tags
 * (task 6.2, the DEL-AL20: the hardcoded BT.601 matrix disagreed with the software path by
 * ~78/255 mean when the frame was tagged BT.709 — the emulator's passthrough never byte-checked
 * the GL picture, so this stayed invisible until the device run).  UNSPECIFIED falls back to
 * swscale's rule: BT.601 limited for SD (<720), BT.709 limited above.
 */
#ifndef CYPLAYER_RENDER_GLES_H
#define CYPLAYER_RENDER_GLES_H

#include <stddef.h>

struct OHNativeWindow;          /* opaque; native_window/external_window.h owns it */

#define RENDER_MODE_LETTERBOX 0
#define RENDER_MODE_CROPFILL  1
#define RENDER_MODE_STRETCH   2

struct renderer;

int  renderer_create(struct renderer **out, char *err, size_t errlen);
/* Store the window + size; the EGL surface is built by the playback thread at its next draw.
 * w/h are the surface's pixel size.  owns = 1 when this renderer created the window (the
 * surfaceId path, xcomp's register) and detach must destroy it; owns = 0 when the framework
 * handed it over (the OnSurfaceCreated callback's window arg) and detach only drops the
 * pointer.  The ArkUI-thread caller is the callback; the register path comes from NAPI. */
int  renderer_attach(struct renderer *r, struct OHNativeWindow *win, unsigned int w,
                     unsigned int h, int owns, char *err, size_t errlen);
/* Surface gone: stop drawing, drop the pointer, destroy the window if we own it.  For 2.4's
 * flow this runs after the playback thread is joined (Stop, then page teardown); the full
 * destroy/recreate contract is D10's, the next layer's. */
void renderer_detach(struct renderer *r);
int  renderer_has_window(struct renderer *r);  /* 1 = a window is attached (poll from a thread) */
void renderer_set_mode(struct renderer *r, int mode);
/* Mirror the quad's V axis — for GL stacks whose window keeps textbook GL semantics (y=-1 at
 * the bottom), where the authored mapping shows the picture upside down.  Default 0 = as
 * authored: the shape the DEL-AL20 presents upright.  Measured 2026-12-02 on the emulator: the
 * gradient strip of golden.mp4's testsrc sat at rows 28..60 of a 320x240 crop, the reference
 * has it at 180..211 — a pure vertical mirror, horizontal correct. */
void renderer_set_flip(struct renderer *r, int on);
/* Surface resize (fullscreen / rotation / window resize, 2026-12-22): the XComponent's pixel
 * size changed while the window is attached.  renderer_draw reads win_w/win_h for its viewport
 * and the aspect math, captured at attach — without this a resized window kept the old-size
 * picture in a corner of the grown surface.  Ignored for non-positive sizes. */
void renderer_set_size(struct renderer *r, unsigned int w, unsigned int h);
/* The default for renderers created LATER — the demo asks before the XComponent's surface
 * exists, so the renderer that ends up drawing may not be built yet. */
void renderer_set_default_flip(int on);
/* Upload one yuv420p frame (planes + strides as the decoder reports them) and draw + swap.
 * colorspace/range are the frame's tags (libavutil's AVColorSpace/AVColorRange values — this
 * header stays libavutil-free); the YUV→RGB matrix follows them, the way swscale's does.
 * Returns 0, or -1 if no window is attached (the caller keeps waiting). */
int  renderer_draw(struct renderer *r, const unsigned char *y, int ystride,
                   const unsigned char *u, int ustride, const unsigned char *v, int vstride,
                   int w, int h, int colorspace, int range);
/* Hardware-decoded frames: the platform decoder hands back NV12 (or NV21) — a Y plane plus one
 * interleaved chroma plane — or planar YUV420P.  chroma_fmt: 0 = planar (u=U, v=V),
 * 1 = NV12 (u = interleaved UV, uv_stride bytes per chroma row), 2 = NV21 (u = VU). */
#define RENDER_CHROMA_PLANAR 0
#define RENDER_CHROMA_NV12   1
#define RENDER_CHROMA_NV21   2
int  renderer_draw_hw(struct renderer *r, const unsigned char *y, int ystride,
                      const unsigned char *u, const unsigned char *v, int uv_stride,
                      int chroma_fmt, int w, int h, int colorspace, int range);
/* Task 5.5 (spec render-pipeline 截图): read back the CURRENT frame — the back buffer right
 * after the draw, before the swap, which is the frame about to be displayed.  Call on the gl
 * thread with the context current (the loop thread — the one rule the spike paid for): the
 * window surface's queue is bound to the thread that created it, and the JS thread cannot
 * borrow the context while the loop is parked (measured 2026-11-02: the borrow's makeCurrent
 * answers but the read answers nothing useful).  A paused instance therefore answers through
 * playback.c's request pattern — the loop answers on its next draw after a wake.  *out is
 * malloc'd RGBA (caller frees); GL entry points via eglGetProcAddress only (the header's rule
 * — the dlsym'd libGLESv2 answers and rasterizes nothing).  Returns 0, or -1 with err written
 * (no window / no context / not the gl thread / readback answered nothing). */
int renderer_readback(struct renderer *r, unsigned char **out, unsigned int *w,
                      unsigned int *h, char *err, size_t errlen);
/* Task 5.5: the shot hook — renderer_draw calls it right before the swap, on the gl thread
 * with the context current, so the back buffer holds the frame just drawn (the frame about to
 * be displayed).  The hook decides whether a shot is pending (playback.c owns the request
 * pattern and registers this at prepare); answering before the first draw cannot work — the
 * loop can park paused before frame 0, with no context yet (measured 2026-11-02). */
typedef void (*renderer_shot_hook)(struct renderer *r, void *arg);
void renderer_set_shot_hook(struct renderer *r, renderer_shot_hook hook, void *arg);

void renderer_destroy(struct renderer *r);
/* Task 4.1: the EGL teardown, run by the thread that made the context current (the loop
 * thread, on its exit) before renderer_destroy's bookkeeping runs. */
void renderer_release_egl(struct renderer *r);

#endif /* CYPLAYER_RENDER_GLES_H */
