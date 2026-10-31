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
 * crop-fill = max, stretch = anisotropic.  The color path is BT.601 limited-range, which is
 * what the goldens' encoder produced (testsrc through swscale at 320x240).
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
/* Upload one yuv420p frame (planes + strides as the decoder reports them) and draw + swap.
 * Returns 0, or -1 if no window is attached (the caller keeps waiting). */
int  renderer_draw(struct renderer *r, const unsigned char *y, int ystride,
                   const unsigned char *u, int ustride, const unsigned char *v, int vstride,
                   int w, int h);
void renderer_destroy(struct renderer *r);
/* Task 4.1: the EGL teardown, run by the thread that made the context current (the loop
 * thread, on its exit) before renderer_destroy's bookkeeping runs. */
void renderer_release_egl(struct renderer *r);

#endif /* CYPLAYER_RENDER_GLES_H */
