/*
 * hw_bridge.c — dlopen/dlsym client for libcyhwdecode.so (see hw_bridge.h).
 *
 * Nothing here links against the media codec NDK: the engine's own CMakeLists has no
 * OH_AVCodec headers or libraries, and libcyffmpeg.so carries no hardware decoder code.
 * The only symbol this file imports from the platform is dlsym's own libc.
 */
#include "hw_bridge.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_tried;
static int g_ok;
static struct cyhw_api g_api;

#define RESOLVE(field, symbol)                              \
  do {                                                      \
    void *sym_ = dlsym(handle, #symbol);                    \
    if (!sym_) {                                            \
      missing_ = #symbol;                                   \
      goto missing;                                         \
    }                                                       \
    memcpy(&g_api.field, &sym_, sizeof sym_);               \
  } while (0)

static int load_locked(char *missing, size_t missing_len) {
  void *handle = dlopen("libcyhwdecode.so", RTLD_NOW | RTLD_LOCAL);
  const char *missing_ = NULL;

  memset(&g_api, 0, sizeof g_api);
  if (!handle) {
    const char *e = dlerror();
    snprintf(missing, missing_len, "dlopen: %s", e ? e : "unknown");
    return -1;
  }
  RESOLVE(version, cyhw_version);
  RESOLVE(probe, cyhw_probe);
  RESOLVE(hw_supported, cyhw_hw_supported);
  RESOLVE(create, cyhw_create);
  RESOLVE(start, cyhw_start);
  RESOLVE(feed, cyhw_feed);
  RESOLVE(get_frame, cyhw_get_frame);
  RESOLVE(release_frame, cyhw_release_frame);
  RESOLVE(interrupt, cyhw_interrupt);
  RESOLVE(flush, cyhw_flush);
  RESOLVE(destroy, cyhw_destroy);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "hwdec: libcyhwdecode.so loaded (%{public}s)", g_api.version ? g_api.version() : "?");
  return 0;

missing:
  snprintf(missing, missing_len, "dlsym(%s) missing", missing_ ? missing_ : "?");
  dlclose(handle);
  memset(&g_api, 0, sizeof g_api);
  return -1;
}

const struct cyhw_api *hw_api(void) {
  int ok;

  pthread_mutex_lock(&g_lock);
  if (!g_tried) {
    char why[200] = "";
    g_tried = 1;
    g_ok = (load_locked(why, sizeof why) == 0);
    if (!g_ok)
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "hwdec: libcyhwdecode.so unavailable — software decode only (%{public}s)", why);
  }
  ok = g_ok;
  pthread_mutex_unlock(&g_lock);
  return ok ? &g_api : NULL;
}