/*
 * The XComponent glue — task 2.4's surface binding, D10's bind side.
 *
 * The ArkTS side creates an XComponent(type: SURFACE) and, in onLoad, hands the controller's
 * surfaceId string (plus the px size from getXComponentSurfaceRect) to registerXComponent, which
 * turns it into an OHNativeWindow via OH_NativeWindow_CreateNativeWindowFromSurfaceId — the
 * installed SDK header, verified 2026-10-23, and the reason libnative_window.so is linked.  The
 * typings have no native-handle getter (the handle path is the libraryname pattern, framework ->
 * native), so the callbacks stay as the D10 hook: registered once the component pointer arrives,
 * they cover destroy/recreate.  For 2.4 the register path IS the attach path.
 *
 * Single instance for 2.4 (one renderer, one XComponent, documented); D10's multi-instance
 * bind/unbind contract — the list scenario's architecture point — is the next layer's shape.
 * The callbacks fire on ArkUI's threads; they only call renderer_attach/detach, which take the
 * renderer's own mutex.  The EGL work stays on the playback thread (render_gles.h's THREADS).
 */
#ifndef CYPLAYER_XCOMP_H
#define CYPLAYER_XCOMP_H

#include <napi/native_api.h>
#include <stddef.h>

struct renderer;

/* Create the renderer and attach the surface (the first thing the demo page does is exactly
 * this, in onLoad, before any Play).  surface_id is the string from getXComponentSurfaceId();
 * width/height are the px size from getXComponentSurfaceRect() — the native side has no other
 * way to the size before the libraryname pattern gives it the component (D10's).  Returns 0, or
 * -1 with the reason in err. */
int xcomp_register(napi_env env, napi_value surface_id, napi_value width, napi_value height,
                   char *err, size_t errlen);

/* The one renderer, created by xcomp_register; NULL before it runs.  Slot 0 — the legacy
 * default instance (handle 0); the lifecycle callbacks serve this slot (the libraryname
 * pattern's component).  Task 4.1's registry entries below are driven by explicit bind/unbind
 * from ArkUI — the list scene's lifecycle is the ArkUI item's (onLoad binds, onDisAppear
 * unbinds), not the callbacks'. */
struct renderer *xcomp_renderer(void);

/* Task 4.1 (D10): the registry.  bind creates a NEW renderer for the named LIVE surface
 * (the surfaceId string from getXComponentSurfaceId(); ArkUI created it) and hands the pointer
 * to the instance; unbind releases the render context and the window we created from the
 * surfaceId (the survival boundary — the instance lives, the surface/context do not).  The
 * window we create here is ours; detach destroys it (the register path's ownership rule). */
int  xcomp_bind(int handle, const char *surface_id, int w, int h, struct renderer **out,
                char *err, size_t errlen);
void xcomp_unbind(int handle);

/* Surface resize (fullscreen / rotation / window resize, 2026-12-22): the bound XComponent's
 * pixel size changed.  handle 0 = the legacy default slot (g_r, the registerXComponent path),
 * 1+ = the registry entry bound to that handle.  Returns 0, or -1 when no renderer is attached
 * for the handle (or the size is non-positive). */
int  xcomp_resize(int handle, int w, int h);

/* Task 4.1's baseline counter: live render contexts (slot 0 + the registry entries in use).
 * The 100-recycle-cycle test asserts this returns to its pre-scroll value. */
int  xcomp_renderer_count(void);

#endif /* CYPLAYER_XCOMP_H */
