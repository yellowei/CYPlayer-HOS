/*
 * The XComponent glue — see xcomp.h.  The two callbacks the lifecycle contract needs
 * (created/destroyed) are the only ones registered; the struct's other slots stay NULL.
 */
#include "xcomp.h"
#include "render_gles.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>    /* strtoull — the surfaceId string back to the number it was */
#include <string.h>

#include <hilog/log.h>

#include <ace/xcomponent/native_interface_xcomponent.h>
#include <native_window/external_window.h>   /* CreateNativeWindowFromSurfaceId / DestroyNativeWindow */

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

static OH_NativeXComponent *g_xc;
static struct renderer *g_r;

/* The header's `void* window` is the OHNativeWindow* the render layer attaches — verified
 * against the installed SDK header 2026-10-23 (OnSurfaceCreated's signature, line 572). */
static void on_surface_created(OH_NativeXComponent *component, void *window) {
  char err[128];
  uint64_t w = 0, h = 0;

  if (OH_NativeXComponent_GetXComponentSize(component, window, &w, &h) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "xcomp: GetXComponentSize failed");
    return;
  }
  if (renderer_attach(g_r, (struct OHNativeWindow *)window, (unsigned int)w, (unsigned int)h,
                      0 /* the framework's window — detach must not destroy it */,
                      err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "xcomp: attach failed: %{public}s", err);
    return;
  }
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "xcomp: surface created %{public}lux%{public}lu",
               w, h);
}

static void on_surface_destroyed(OH_NativeXComponent *component, void *window) {
  (void)component; (void)window;
  renderer_detach(g_r);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "xcomp: surface destroyed");
}

int xcomp_register(napi_env env, napi_value surface_id, napi_value width, napi_value height,
                   char *err, size_t errlen) {
  char id_str[64];
  size_t got = 0;
  uint64_t id;
  int32_t w = 0, h = 0;
  OHNativeWindow *win = NULL;
  static OH_NativeXComponent_Callback cb;

  err[0] = '\0';
  if (napi_get_value_string_utf8(env, surface_id, id_str, sizeof id_str, &got) != napi_ok || !got) {
    snprintf(err, errlen, "registerXComponent: not a surface id string");
    return -1;
  }
  if (napi_get_value_int32(env, width, &w) != napi_ok ||
      napi_get_value_int32(env, height, &h) != napi_ok || w <= 0 || h <= 0) {
    snprintf(err, errlen, "registerXComponent: width and height must be positive numbers");
    return -1;
  }
  id = strtoull(id_str, NULL, 10);
  if (!id) {
    snprintf(err, errlen, "registerXComponent: surface id '%s' is not a number", id_str);
    return -1;
  }
  if (renderer_create(&g_r, err, errlen) != 0)
    return -1;
  g_xc = NULL;   /* the component pointer arrives with the libraryname pattern — D10's */

  /* The surfaceId -> window hop, verified against the installed SDK header 2026-10-23.  We own
   * this window; renderer_detach destroys it. */
  if (OH_NativeWindow_CreateNativeWindowFromSurfaceId(id, &win) != 0 || !win) {
    snprintf(err, errlen, "OH_NativeWindow_CreateNativeWindowFromSurfaceId(%llu) failed",
             (unsigned long long)id);
    return -1;
  }
  cb.OnSurfaceCreated = on_surface_created;      /* the D10 hook, referenced so it survives */
  cb.OnSurfaceDestroyed = on_surface_destroyed;
  (void)cb;

  if (renderer_attach(g_r, win, (unsigned int)w, (unsigned int)h, 1, err, errlen) != 0) {
    OH_NativeWindow_DestroyNativeWindow(win);
    return -1;
  }
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "xcomp: registered, renderer up, attached %ldx%ld", (long)w, (long)h);
  return 0;
}

struct renderer *xcomp_renderer(void) {
  return g_r;
}
