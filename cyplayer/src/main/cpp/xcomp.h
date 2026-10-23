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

/* The one renderer, created by xcomp_register; NULL before it runs. */
struct renderer *xcomp_renderer(void);

#endif /* CYPLAYER_XCOMP_H */
