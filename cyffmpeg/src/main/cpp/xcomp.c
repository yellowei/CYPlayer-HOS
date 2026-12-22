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

/* Task 4.1 (D10): the registry.  Slot 0 is the legacy default (g_xc/g_r above — the callbacks
 * serve it); registry entries (handle 1+) are driven by explicit bind/unbind from ArkUI. */
#define XCOMP_MAX_SLOTS 8
struct surface_entry {
  unsigned long long id;         /* the surfaceId number, 0 = free slot */
  OHNativeWindow *win;           /* ours (created from the surfaceId) — unbind destroys it */
  struct renderer *r;            /* the bound instance's render context */
  int handle;
};
static struct surface_entry g_entries[XCOMP_MAX_SLOTS];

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

/* Task 4.1 (D10): the registry's bind/unbind (the header states the contract).  The size comes
 * from the ArkTS side (getXComponentSurfaceRect — the register path's rule: no other way to the
 * size before the libraryname pattern). */
int xcomp_bind(int handle, const char *surface_id, int w, int h, struct renderer **out,
               char *err, size_t errlen) {
  struct surface_entry *e = NULL;
  unsigned long long id = strtoull(surface_id, NULL, 10);
  int i;

  err[0] = '\0';
  if (!id || w <= 0 || h <= 0) {
    snprintf(err, errlen, "bind: bad surface id '%s' or size %dx%d", surface_id, w, h);
    return -1;
  }
  for (i = 0; i < XCOMP_MAX_SLOTS; i++)
    if (g_entries[i].id && g_entries[i].handle == handle) { e = &g_entries[i]; break; }
  if (!e)
    for (i = 0; i < XCOMP_MAX_SLOTS; i++)
      if (!g_entries[i].id) { e = &g_entries[i]; break; }
  if (!e) { snprintf(err, errlen, "bind: the surface registry is full"); return -1; }
  if (!e->id) {
    if (OH_NativeWindow_CreateNativeWindowFromSurfaceId(id, &e->win) != 0 || !e->win) {
      snprintf(err, errlen, "bind: CreateNativeWindowFromSurfaceId(%llu) failed", id);
      return -1;
    }
    if (renderer_create(&e->r, err, errlen) != 0) {
      OH_NativeWindow_DestroyNativeWindow(e->win);
      e->win = NULL;
      return -1;
    }
    e->id = id;
    e->handle = handle;
  }
  if (renderer_attach(e->r, e->win, (unsigned int)w, (unsigned int)h, 1, err, errlen) != 0)
    return -1;
  *out = e->r;
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "xcomp: bound instance %{public}d to %{public}llx %dx%d",
               handle, id, w, h);
  return 0;
}

int xcomp_renderer_count(void) {
  int n = g_r ? 1 : 0;   /* slot 0 — the legacy default's renderer */
  for (int i = 0; i < XCOMP_MAX_SLOTS; i++)
    if (g_entries[i].r)
      n++;
  return n;
}

void xcomp_unbind(int handle) {
  for (int i = 0; i < XCOMP_MAX_SLOTS; i++) {
    struct surface_entry *e = &g_entries[i];
    if (e->id && e->handle == handle) {
      if (e->r)
        renderer_destroy(e->r);          /* detach inside — it owns the window it attached */
      e->r = NULL;
      e->win = NULL;
      e->id = 0;
      e->handle = 0;
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "xcomp: unbound instance %{public}d", handle);
      return;
    }
  }
}

int xcomp_resize(int handle, int w, int h) {
  if (w <= 0 || h <= 0)
    return -1;
  if (handle == 0) {
    if (!g_r)
      return -1;
    renderer_set_size(g_r, (unsigned int)w, (unsigned int)h);
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                 "xcomp: resize instance 0 -> %dx%d", w, h);
    return 0;
  }
  for (int i = 0; i < XCOMP_MAX_SLOTS; i++) {
    struct surface_entry *e = &g_entries[i];
    if (e->id && e->handle == handle && e->r) {
      renderer_set_size(e->r, (unsigned int)w, (unsigned int)h);
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "xcomp: resize instance %{public}d -> %dx%d", handle, w, h);
      return 0;
    }
  }
  return -1;
}
