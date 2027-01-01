/*
 * Task 1.2's spike surface — the smallest thing that proves the whole chain is real:
 * ArkTS -> NAPI -> a .so that links FFmpeg, mbedtls, libsmb2, sonic and zlib, and calls
 * into each of them.
 *
 * Six functions:
 *   avVersion()    -> av_version_info().  The task's first verification point.
 *   depsReport()   -> touches mbedtls, zlib and sonic by name.  Without this the spec's
 *                     "静态链入交付的 .so" claim is vacuous for those three: a static
 *                     archive contributes only what is referenced, so an unreferenced one
 *                     simply is not in the .so at all, and nothing would notice.
 *   smbProbe()     -> the D3 bridge.  The task's second verification point.
 *   probeStreams() -> task 2.1's demux layer, exposed so the golden-file test can assert on
 *                     it from ArkTS.  Thin on purpose: the thing under test is demux.c, and
 *                     this function only marshals.
 *   decodeStream() -> task 2.2's decode layer, same arrangement.  The thing under test is
 *                     decode.c; this only marshals, and the frame records come over as plain
 *                     objects so the ArkTS test can diff them against the baseline field for
 *                     field.
 *   hwProbe()      -> task 2.3's spike: run the OH_AVCodec init ladder for AVC and HEVC on
 *                     THIS device and report each step.  See hwprobe.h for the question.
 *   registerXComponent / playVideo / setMode / stopVideo
 *                  -> task 2.4's surface binding and the demo's playback controls.  Not thin
 *                     marshals: they own the render layer (xcomp.c, render_gles.c) and the
 *                     playback thread (playback.c), and the picture on screen is the test.
 *
 * The device half of 1.2 is what reads these; the build half is what this file is.
 */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <stdbool.h>   /* the optional useHw arg (task 2.3) — the napi headers do not pull it in */
#include <pthread.h>   /* task 5.5: the g_shot_fb lock (the worker thread reads what the pipeline thread writes) */

#include <napi/native_api.h>
#include <node_api.h>          /* struct napi_module, NAPI_MODULE, napi_module_register */
#include <hilog/log.h>

#include <libavutil/avutil.h>  /* av_version_info() lives here */
#include <libavutil/mem.h>
#include <mbedtls/version.h>   /* mbedtls_version_get_number() */
#include <zlib.h>              /* zlibVersion(), from the sysroot — see D2 */
#include <sonic.h>

#include "avio_smbp.h"
#include "demux.h"
#include "decode.h"
#include "hw_bridge.h"
#include "renderprobe.h"
#include "audiospike.h"
#include "xcomp.h"
#include "playback.h"
#include "ffmain.h"
#include "subtitles.h"

/* The RGB fallback bridge (task 2.5) — see playback.h's playback_set_rgb_sink.  The playback
 * thread posts RGBA frames through a threadsafe function; the JS thread builds a PixelMap per
 * frame (D4's "回退路径用 ArkUI Image + PixelMap").  The per-frame copy is the fallback's cost —
 * the YUV main path is the one that must not pay it (design line 11). */
typedef struct {
  int w, h, stride, instance;   /* instance: task 4.1's routing field (0 = the legacy default) */
  size_t len;
  uint8_t data[];              /* the RGBA pixels, copied here by the sink — the caller's buffer
                                  dies the moment the sink returns */
} rgb_pkt;

static napi_threadsafe_function g_rgb_tsfn;
static napi_ref g_rgb_jsfn;

static void rgb_buf_finalize(napi_env env, void *info, void *hint) {
  (void)env; (void)info;
  free(hint);                  /* the packet — the ArrayBuffer wrapped its payload */
}

static void rgb_call_js(napi_env env, napi_value js_cb, void *context, void *data) {
  rgb_pkt *pkt = (rgb_pkt *)data;
  napi_value buf, w_v, h_v, s_v, inst_v, global, argv[5];

  (void)context;
  if (!js_cb) { free(pkt); return; }   /* the tsfn is torn down — nothing to call */
  if (napi_create_external_arraybuffer(env, pkt->data, pkt->len, rgb_buf_finalize, pkt,
                                       &buf) != napi_ok) {
    free(pkt);
    return;
  }
  napi_create_int32(env, pkt->w, &w_v);
  napi_create_int32(env, pkt->h, &h_v);
  napi_create_int32(env, pkt->stride, &s_v);
  napi_create_int32(env, pkt->instance, &inst_v);   /* task 4.1: the routing field */
  argv[0] = buf; argv[1] = w_v; argv[2] = h_v; argv[3] = s_v; argv[4] = inst_v;
  napi_get_global(env, &global);
  napi_call_function(env, global, js_cb, 5, argv, NULL);
  /* the packet's lifetime now belongs to the ArrayBuffer's finalize */
}

/* Task 5.5 (spec 截图): the fallback path's answer — the last frame the sink delivered IS
 * the displayed frame on this path (the spec's 两种渲染路径下结果一致: the GL path answers a
 * readback, this path answers its own last delivery; Screenshot.test.ets checks both against
 * the reference tool's extracted frame).  Kept per instance (task 4.1's routing field); the
 * verb below answers from here when the instance's live path is the fallback. */
static struct { int instance; int w, h, stride; size_t len; unsigned char *px; } g_shot_fb[8];
/* Task 5.5: the verb answers from here on a worker thread (the async conversion) while
 * rgb_sink rewrites it from the pipeline thread — the kept frame is read and written under
 * this lock. */
static pthread_mutex_t g_shot_fb_m = PTHREAD_MUTEX_INITIALIZER;

static void rgb_sink(const uint8_t *rgba, int w, int h, int stride, int instance) {
  rgb_pkt *pkt;
  size_t len = (size_t)h * (size_t)stride;
  int slot = instance < 8 ? instance : 0;   /* the fallback keeps the last frame per instance */

  if (!g_rgb_tsfn)
    return;
  pkt = malloc(offsetof(rgb_pkt, data) + len);
  if (!pkt)
    return;
  pkt->w = w; pkt->h = h; pkt->stride = stride; pkt->len = len; pkt->instance = instance;
  memcpy(pkt->data, rgba, len);
  if (slot < 8) {
    unsigned char *keep = malloc(len);
    if (keep) {
      pthread_mutex_lock(&g_shot_fb_m);   /* task 5.5: the verb reads this from a worker thread */
      free(g_shot_fb[slot].px);
      memcpy(keep, rgba, len);
      g_shot_fb[slot].px = keep; g_shot_fb[slot].instance = instance;
      g_shot_fb[slot].w = w; g_shot_fb[slot].h = h; g_shot_fb[slot].stride = stride;
      g_shot_fb[slot].len = len;
      pthread_mutex_unlock(&g_shot_fb_m);
    }
  }
  if (napi_call_threadsafe_function(g_rgb_tsfn, pkt, napi_tsfn_nonblocking) != napi_ok)
    free(pkt);   /* queue full or closed — drop the frame; the fallback must not block the pipeline */
}

/* Task 5.5's verb (playback.h).  handle 0 = the default instance (the demo's shape).  The GL
 * path goes through playback_screenshot (the loop thread answers — the readback refuses other
 * callers, render_gles.h); the fallback path answers from g_shot_fb (the last frame this
 * instance's sink delivered).  Which path is live is the frame format's — the answer is
 * whichever one is displaying this instance's frames.
 *
 * ASYNC (the .d.ts says Promise): the GL path's answer needs the loop to WAKE — a paused loop
 * parks and never answers on its own, and the JS thread cannot borrow the context while parked
 * (measured 2026-11-02: the borrow's makeCurrent answers but the read answers nothing useful).
 * So the request pattern's poll runs on the worker thread below, which leaves the JS thread
 * free to resume the loop between the request and the answer — the shape Screenshot.test.ets
 * drives.  The ffmpegCommand pattern (this file's own async precedent). */
typedef struct {
  int handle;
  napi_deferred deferred;
  napi_async_work work;
  unsigned char *px;      /* malloc'd answer — the readback's buffer, or the locked copy of the
                           * kept fallback frame; freed in complete after the JS-thread copy */
  unsigned int w, h;
  int stride;
  char err[256];          /* empty = answered */
} shot_job;

/* The fallback's kept frame, copied under the lock (rgb_sink rewrites it from the pipeline
 * thread).  0 on a copy, -1 when the slot is empty. */
static int shot_fb_copy(shot_job *j, int slot) {
  int rc = -1;

  pthread_mutex_lock(&g_shot_fb_m);
  if (g_shot_fb[slot].px) {
    unsigned char *keep = malloc(g_shot_fb[slot].len);
    if (keep) {
      memcpy(keep, g_shot_fb[slot].px, g_shot_fb[slot].len);
      j->px = keep;
      j->w = (unsigned)g_shot_fb[slot].w;
      j->h = (unsigned)g_shot_fb[slot].h;
      j->stride = g_shot_fb[slot].stride;
      rc = 0;
    }
  }
  pthread_mutex_unlock(&g_shot_fb_m);
  return rc;
}

static void shot_execute(napi_env env, void *data, void *hint) {
  shot_job *j = (shot_job *)data;
  int handle = j->handle;
  int is_fallback = 0;

  (void)env; (void)hint;
  if (handle >= 1 && handle <= 8 && shot_fb_copy(j, handle) == 0)
    is_fallback = 1;   /* a registry instance on the fallback path answers here */
  if (!is_fallback) {
    if (playback_screenshot(handle, &j->px, &j->w, &j->h, j->err, sizeof j->err) != 0) {
      if (handle == 0 && shot_fb_copy(j, 0) == 0)
        is_fallback = 1;   /* the default instance on the fallback path */
      else
        return;            /* err written — complete rejects */
    }
    j->stride = (int)j->w * 4;   /* the readback is packed RGBA */
  }
  if (is_fallback && playback_fallback_active(handle) != 1) {
    /* the fallback keeps the frame, but the GL path is live — answer the GL path's readback
     * instead (the spec's 一致 is the two paths answering the SAME frame; the test drives one
     * path at a time, so the live path answers). */
    free(j->px);
    j->px = NULL;
    if (playback_screenshot(handle, &j->px, &j->w, &j->h, j->err, sizeof j->err) != 0)
      return;
    j->stride = (int)j->w * 4;
  }
}

static void shot_complete(napi_env env, napi_status status, void *data) {
  shot_job *j = (shot_job *)data;

  (void)status;
  if (j->err[0]) {
    napi_value msg;
    OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG, "screenshot reject: %{public}s", j->err);
    napi_create_string_utf8(env, j->err, NAPI_AUTO_LENGTH, &msg);
    napi_reject_deferred(env, j->deferred, msg);
  } else if (!j->px || !j->w || !j->h) {
    /* task 6.2 (the DEL-AL20): the answer arrived with no pixels — the SIGSEGV this guard
     * replaces was a NULL memcpy here (faultlogger cppcrash 20261102212555).  The code
     * shouldn't reach here with px NULL (the poll only reports success with a buffer); the
     * guard makes the failure name itself instead of killing the process. */
    napi_value msg;
    OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                 "screenshot complete: answered with no pixels (px=%{public}d w=%{public}u h=%{public}u)",
                 j->px ? 1 : 0, j->w, j->h);
    snprintf(j->err, sizeof j->err, "screenshot: answered with no pixels");
    napi_create_string_utf8(env, j->err, NAPI_AUTO_LENGTH, &msg);
    napi_reject_deferred(env, j->deferred, msg);
  } else {
    napi_value result, buf, w_v, h_v, s_v;
    void *dst = NULL;
    size_t bytes = (size_t)j->h * (size_t)j->stride;
    napi_create_int32(env, (int)j->w, &w_v);
    napi_create_int32(env, (int)j->h, &h_v);
    napi_create_int32(env, j->stride, &s_v);
    /* Task 6.2 (the DEL-AL20): the create's return was unchecked — when it failed, buf was
     * garbage and the set_named_property below crashed in the ark runtime (faultlogger
     * cppcrash 20261102213019).  And the OHOS impl answers a NULL data out-param with a
     * failure (the resolve path had never run anywhere before the device — the emulator's
     * GL path never answered, the fallback tests use the callback) — hand it a real pointer
     * and copy straight through it. */
    napi_status st = napi_create_arraybuffer(env, bytes, &dst, &buf);
    OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                 "screenshot complete: w=%{public}u h=%{public}u stride=%{public}d bytes=%{public}u create=%{public}d",
                 j->w, j->h, j->stride, (unsigned)bytes, (int)st);
    if (st != napi_ok || !dst) {
      napi_value msg;
      snprintf(j->err, sizeof j->err, "screenshot: arraybuffer alloc failed (%u B)", (unsigned)bytes);
      napi_create_string_utf8(env, j->err, NAPI_AUTO_LENGTH, &msg);
      napi_reject_deferred(env, j->deferred, msg);
      free(j->px);
      napi_delete_async_work(env, j->work);
      free(j);
      return;
    }
    memcpy(dst, j->px, bytes);
    napi_create_object(env, &result);
    napi_set_named_property(env, result, "buffer", buf);
    napi_set_named_property(env, result, "width", w_v);
    napi_set_named_property(env, result, "height", h_v);
    napi_set_named_property(env, result, "stride", s_v);
    napi_resolve_deferred(env, j->deferred, result);
  }
  free(j->px);
  napi_delete_async_work(env, j->work);
  free(j);
}

static napi_value screenshot(napi_env env, napi_callback_info info) {
  napi_value argv0, promise, resource_name;
  size_t argc = 1;
  shot_job *j;
  int handle = 0;
  napi_valuetype ty;

  if (napi_get_cb_info(env, info, &argc, &argv0, NULL, NULL) != napi_ok) {
    napi_throw_error(env, NULL, "screenshot(handle?)");
    return NULL;
  }
  if (argc >= 1) {
    napi_typeof(env, argv0, &ty);
    if (ty == napi_number)
      napi_get_value_int32(env, argv0, &handle);
  }
  j = calloc(1, sizeof *j);
  if (!j) {
    napi_throw_error(env, NULL, "out of memory");
    return NULL;
  }
  j->handle = handle;
  napi_create_promise(env, &j->deferred, &promise);
  napi_create_string_utf8(env, "cyplayer_screenshot", NAPI_AUTO_LENGTH, &resource_name);
  if (napi_create_async_work(env, NULL, resource_name, shot_execute, shot_complete,
                             j, &j->work) != napi_ok) {
    free(j);
    napi_throw_error(env, NULL, "screenshot: async work failed");
    return NULL;
  }
  napi_queue_async_work(env, j->work);
  return promise;
}

/* Task 6.2 test hook (playback.h): route even yuv420p through the RGB fallback, so ONE fixture
 * can be answered by both render paths and the spec's 一致 is checked directly on one frame.
 * Test-only — the .d.ts says so (the spec promises the fallback on format, not a public switch;
 * the probe verbs renderProbe/hwProbe are the same test-surface precedent). */
static napi_value setForceFallback(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  size_t argc = 2;
  int32_t handle = 0;
  bool on = false;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 2) {
    napi_throw_error(env, NULL, "setForceFallback(handle, on)");
    return NULL;
  }
  napi_get_value_int32(env, argv[0], &handle);
  napi_get_value_bool(env, argv[1], &on);
  playback_set_force_fallback(handle, on ? 1 : 0);
  return NULL;
}

/* fix-4k-hevc-playback 3.2 test hook (playback.h): cap the NEXT video open's frame threads —
 * reproduces the single-thread lag after the D1 fix so the D3 degraded path is testable.
 * Test-only, the setForceFallback precedent; 0 restores the policy default. */
static napi_value setVideoThreadLimitForTest(napi_env env, napi_callback_info info) {
  napi_value argv[1];
  size_t argc = 1;
  int32_t limit = 0;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1) {
    napi_throw_error(env, NULL, "setVideoThreadLimitForTest(limit)");
    return NULL;
  }
  napi_get_value_int32(env, argv[0], &limit);
  playback_set_video_thread_limit_for_test(limit);
  return NULL;
}

/* 2026-12-24 test hook (playback.h): the audio renderer's ACTUAL volume, [0,1] (-1 = no audio
 * path).  Read-only observability so a "renderer starts at 0.0" regression is machine-checkable
 * (the device hilog showed SetStreamVolume 0.000000 right after Start before this fix). */
static napi_value audioVolumeForTest(napi_env env, napi_callback_info info) {
  napi_value argv[1], out;
  size_t argc = 1;
  int32_t handle = 0;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1) {
    napi_throw_error(env, NULL, "audioVolumeForTest(handle)");
    return NULL;
  }
  napi_get_value_int32(env, argv[0], &handle);
  napi_create_double(env, (double)playback_audio_volume_for_test(handle), &out);
  return out;
}

/* fix-4k-hevc-playback D3: the degradation level (0 normal / 1 NONREF) — read-only
 * observability beside the degraded/recovered events, so a test never depends on catching
 * an event it might have missed. */
static napi_value isDegraded(napi_env env, napi_callback_info info) {
  napi_value argv[1], out;
  size_t argc = 1;
  int32_t handle = 0;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1) {
    napi_throw_error(env, NULL, "isDegraded(handle)");
    return NULL;
  }
  napi_get_value_int32(env, argv[0], &handle);
  napi_get_boolean(env, playback_degraded(handle) > 0, &out);
  return out;
}

/* fix-4k-hevc-playback: 1 while the instance decodes video on the hardware path
 * (libcyhwdecode), 0 on software — observability beside the additive decode-fallback event. */
static napi_value isHwDecodeActive(napi_env env, napi_callback_info info) {
  napi_value argv[1], out;
  size_t argc = 1;
  int32_t handle = 0;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1) {
    napi_throw_error(env, NULL, "isHwDecodeActive(handle)");
    return NULL;
  }
  napi_get_value_int32(env, argv[0], &handle);
  napi_get_boolean(env, playback_hw_active(handle) > 0, &out);
  return out;
}

/* hwdecode-availability: is the optional hardware-decode module (@cy/harmonyos-hwdecode,
 * libcyhwdecode.so) present in this app?  hw_api() dlopens it once (cached) and returns NULL
 * when the package was not bundled.  The player UI reads this to decide whether the built-in
 * decode button is usable or greyed out ("未引入硬解SDK") — availability follows the dependency,
 * not the running kernel.  No args. */
/* hwdecode-status: 0 = usable (module bundled AND the device exposes a hardware decoder);
 * 1 = module not bundled; 2 = module bundled but the device has no hardware decode (emulator /
 * software-only) — the button greys out with a "当前设备不支持硬解" hint in that case. */
static int hw_decode_status(void) {
  const struct cyhw_api *api = hw_api();
  if (!api)
    return 1;
  if (!api->hw_supported || !api->hw_supported())
    return 2;
  return 0;
}

static napi_value isHwDecodeAvailable(napi_env env, napi_callback_info info) {
  napi_value out;
  (void)info;
  napi_get_boolean(env, hw_decode_status() == 0, &out);
  return out;
}

static napi_value hwDecodeStatus(napi_env env, napi_callback_info info) {
  napi_value out;
  (void)info;
  napi_create_int32(env, hw_decode_status(), &out);
  return out;
}

/* The hardwareDecode preference (playback.h): on=true asks for the hardware main path (the
 * default), on=false forces software.  Prepare-time — the next prepare applies it. */
static napi_value setHwDecodeH(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  size_t argc = 2;
  int32_t handle = 0;
  bool on = false;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 2) {
    napi_throw_error(env, NULL, "setHwDecodeH(handle, on)");
    return NULL;
  }
  napi_get_value_int32(env, argv[0], &handle);
  napi_get_value_bool(env, argv[1], &on);
  playback_set_hw_decode(handle, on ? 1 : 0);
  return NULL;
}

static napi_value setRenderFlip(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  size_t argc = 2;
  int32_t handle = 0;
  bool on = false;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 2) {
    napi_throw_error(env, NULL, "setRenderFlip(handle, on)");
    return NULL;
  }
  napi_get_value_int32(env, argv[0], &handle);
  napi_get_value_bool(env, argv[1], &on);
  playback_set_render_flip(handle, on ? 1 : 0);
  return NULL;
}

static napi_value setRgbFallbackCallback(napi_env env, napi_callback_info info) {
  napi_value argv[1], resource_name;
  size_t argc = 1;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1) {
    napi_throw_error(env, NULL, "setRgbFallbackCallback(fn)");
    return NULL;
  }
  if (g_rgb_tsfn) {
    napi_release_threadsafe_function(g_rgb_tsfn, napi_tsfn_release);
    g_rgb_tsfn = NULL;
  }
  if (g_rgb_jsfn) {
    napi_delete_reference(env, g_rgb_jsfn);
    g_rgb_jsfn = NULL;
  }
  napi_create_reference(env, argv[0], 1, &g_rgb_jsfn);   /* keep the JS fn alive across frames */
  napi_create_string_utf8(env, "cyplayer_rgb_fallback", NAPI_AUTO_LENGTH, &resource_name);
  if (napi_create_threadsafe_function(env, argv[0], NULL, resource_name, 0, 1, NULL, NULL, NULL,
                                      rgb_call_js, &g_rgb_tsfn) != napi_ok) {
    napi_throw_error(env, NULL, "setRgbFallbackCallback: threadsafe function failed");
    return NULL;
  }
  playback_set_rgb_sink(rgb_sink);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "rgb fallback bridge up");
  return NULL;
}

/* hilog/log.h defines both of these itself (as 0 and NULL), so they have to be dropped
 * before they can be set — otherwise -Wmacro-redefined fires on every line. */
#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123      /* arbitrary app domain */
#define LOG_TAG    "cyplayer"

/* How many bytes smbProbe reads back.  Enough to show the read callback ran, small
 * enough that a failure is obviously a failure. */
#define PROBE_BYTES 16

static char *arg_str(napi_env env, const napi_value *argv, size_t idx, char *buf, size_t len) {
  napi_valuetype ty;
  size_t got = 0;

  napi_typeof(env, argv[idx], &ty);
  if (ty != napi_string)
    return NULL;
  if (napi_get_value_string_utf8(env, argv[idx], buf, len, &got) != napi_ok)
    return NULL;
  return buf;
}

static void set_str(napi_env env, napi_value obj, const char *key, const char *val) {
  napi_value v;
  napi_create_string_utf8(env, val ? val : "", val ? strlen(val) : 0, &v);
  napi_set_named_property(env, obj, key, v);
}

/* Numbers go out as JS numbers, not strings, so the ArkTS test can compare them with ===
 * against the baseline.  int64 is exact for every value here — the largest is a duration in
 * microseconds of a six-second file, six million, nowhere near 2^53 — so there is no
 * precision argument for stringifying them, and stringifying them would only add a parse. */
static void set_i32(napi_env env, napi_value obj, const char *key, int32_t val) {
  napi_value v;
  napi_create_int32(env, val, &v);
  napi_set_named_property(env, obj, key, v);
}

static void set_i64(napi_env env, napi_value obj, const char *key, long long val) {
  napi_value v;
  napi_create_int64(env, (int64_t)val, &v);
  napi_set_named_property(env, obj, key, v);
}

static napi_value avVersion(napi_env env, napi_callback_info info) {
  const char *v = av_version_info();
  napi_value out;

  (void)info;   /* no arguments — the signature is fixed by napi_property_descriptor */

  /* The point of the spike: if FFmpeg were not really linked, this would not answer. */
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "av_version_info = %{public}s", v);
  napi_create_string_utf8(env, v ? v : "", v ? strlen(v) : 0, &out);
  return out;
}

static napi_value depsReport(napi_env env, napi_callback_info info) {
  napi_value out;
  char mv_buf[32], sonic_buf[32];
  const char *ff = av_version_info();
  const char *zl = zlibVersion();
  unsigned int mv = mbedtls_version_get_number();
  sonicStream s;

  (void)info;   /* no arguments — the signature is fixed by napi_property_descriptor */

  /* Each call below is a real reference, which is what pulls the archive member in.
   * If any of these ever comes back empty, that library stopped linking — that is the
   * regression this function exists to catch. */
  napi_create_object(env, &out);

  snprintf(mv_buf, sizeof mv_buf, "%u.%u.%u", (mv >> 24) & 0xff, (mv >> 16) & 0xff, (mv >> 8) & 0xff);

  s = sonicCreateStream(48000, 1);
  snprintf(sonic_buf, sizeof sonic_buf, "%s", s ? "create/destroy ok" : "create FAILED");
  if (s)
    sonicDestroyStream(s);

  set_str(env, out, "ffmpeg", ff);
  set_str(env, out, "mbedtls", mv_buf);
  set_str(env, out, "zlib", zl);
  set_str(env, out, "sonic", sonic_buf);

  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "deps ffmpeg=%{public}s mbedtls=%{public}s zlib=%{public}s sonic=%{public}s",
               ff, mv_buf, zl, sonic_buf);

  return out;
}

static napi_value smbProbe(napi_env env, napi_callback_info info) {
  /* server, share, path, user, password, domain */
  #define NARG 6
  napi_value argv[NARG];
  size_t argc = NARG;
  char sv[256], sh[256], pt[256], us[256], pw[256], dm[256];
  struct smb_target t;
  AVIOContext *avio;
  char err[256];
  unsigned char head[PROBE_BYTES];
  char hex[PROBE_BYTES * 3];
  int got, i;
  napi_value out, v;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 3) {
    napi_throw_error(env, NULL, "smbProbe(server, share, path[, user, password, domain])");
    return NULL;
  }

  memset(&t, 0, sizeof t);
  t.server   = arg_str(env, argv, 0, sv, sizeof sv);
  t.share    = arg_str(env, argv, 1, sh, sizeof sh);
  t.path     = arg_str(env, argv, 2, pt, sizeof pt);
  t.user     = argc > 3 ? arg_str(env, argv, 3, us, sizeof us) : NULL;
  t.password = argc > 4 ? arg_str(env, argv, 4, pw, sizeof pw) : NULL;
  t.domain   = argc > 5 ? arg_str(env, argv, 5, dm, sizeof dm) : NULL;
  t.timeout_s = 10;

  if (!t.server || !t.share || !t.path) {
    napi_throw_error(env, NULL, "server, share and path are required");
    return NULL;
  }

  avio = avio_smbp_open(&t, err, sizeof err);
  if (!avio) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "smbp open failed: %{public}s", err);
    napi_throw_error(env, NULL, err[0] ? err : "bridge open failed");
    return NULL;
  }

  /* av_read_frame's way in: the buffer is refilled through our read callback.  A short
   * read is fine and interesting — it is what a real stream does — but 0 or a negative
   * here means the callback never produced anything, which is the thing being tested. */
  got = (int)avio_read(avio, head, PROBE_BYTES);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "smbp first read = %{public}d bytes", got);

  hex[0] = '\0';
  for (i = 0; i < (got > 0 ? got : 0); i++) {
    char b[4];
    snprintf(b, sizeof b, "%02x", head[i]);
    strncat(hex, b, sizeof hex - strlen(hex) - 1);
    if (i + 1 < got) strncat(hex, " ", sizeof hex - strlen(hex) - 1);
  }

  napi_create_object(env, &out);
  set_str(env, out, "head", hex);

  /* Report the size through the bridge's own seek, called with AVSEEK_SIZE — the path
   * D3 flagged as the one most likely to be wrong, so it gets exercised here rather
   * than being read off the fstat we already had. */
  {
    long long sz = (long long)avio->seek(avio->opaque, 0, AVSEEK_SIZE);
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "smbp size via AVSEEK_SIZE = %{public}lld", sz);
    napi_create_int64(env, sz, &v);
    napi_set_named_property(env, out, "size", v);
  }

  avio_smbp_close(avio);
  return out;
  #undef NARG
}

/* Field names here are the demux.h struct fields verbatim, and that is deliberate: the
 * baseline in tests/golden/expected.json is written with these same names so the ArkTS
 * comparison is field-for-field with no mapping layer in between.  A mapping layer is where
 * a test starts agreeing with itself instead of agreeing with the reference tool. */
static void set_stream(napi_env env, napi_value obj, const struct demux_stream *s) {
  set_i32(env, obj, "index", s->index);
  set_str(env, obj, "codec_type", s->codec_type);
  set_str(env, obj, "codec_name", s->codec_name);
  set_str(env, obj, "profile", s->profile);
  set_i32(env, obj, "width", s->width);
  set_i32(env, obj, "height", s->height);
  set_str(env, obj, "pix_fmt", s->pix_fmt);
  set_i32(env, obj, "sample_rate", s->sample_rate);
  set_i32(env, obj, "channels", s->channels);
  set_str(env, obj, "channel_layout", s->channel_layout);
  set_i64(env, obj, "duration_us", s->duration_us);
  set_i64(env, obj, "nb_frames", s->nb_frames);
  set_str(env, obj, "language", s->language);
}

static napi_value probeStreams(napi_env env, napi_callback_info info) {
  napi_value argv[1];
  size_t argc = 1;
  char url[1024], err[256];
  struct demux_info di;
  napi_value out, arr, item;
  uint32_t i;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1) {
    napi_throw_error(env, NULL, "probeStreams(url)");
    return NULL;
  }
  if (!arg_str(env, argv, 0, url, sizeof url)) {
    napi_throw_error(env, NULL, "probeStreams: url must be a string");
    return NULL;
  }

  if (demux_probe(url, &di, err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "probe %{public}s: %{public}s",
                 url, err);
    napi_throw_error(env, NULL, err[0] ? err : "probe failed");
    return NULL;
  }

  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "probe %{public}s: %{public}u streams",
               url, di.nb_streams);

  napi_create_object(env, &out);
  set_str(env, out, "container", di.container);
  set_i64(env, out, "duration_us", di.duration_us);
  set_i32(env, out, "nb_streams", (int32_t)di.nb_streams);

  napi_create_array_with_length(env, di.nb_streams, &arr);
  for (i = 0; i < di.nb_streams; i++) {
    napi_create_object(env, &item);
    set_stream(env, item, &di.streams[i]);
    napi_set_element(env, arr, i, item);
  }
  napi_set_named_property(env, out, "streams", arr);

  return out;
}

/* Same rule as set_stream above: these are decode.h's field names, and the baseline in
 * tests/golden/expected_frames.json uses them too.
 *
 * The bridge sends EVERY field on every frame, always.  The baseline is the one that omits
 * some — it drops anything the reference tool did not report, because a baseline that
 * fabricates a value asserts a thing the reference never said.  So the ArkTS test walks the
 * BASELINE's keys and compares those, and a field the baseline does not have is simply not
 * asserted.  That asymmetry is the design, and it is why nothing here is optional. */
static void set_frame(napi_env env, napi_value obj, const struct decode_frame *f) {
  set_i64(env, obj, "pts_us", f->pts_us);
  set_i64(env, obj, "duration_us", f->duration_us);
  set_i32(env, obj, "key", f->key);
  set_str(env, obj, "pix_fmt", f->pix_fmt);
  set_str(env, obj, "pict_type", f->pict_type);
  set_i32(env, obj, "width", f->width);
  set_i32(env, obj, "height", f->height);
  set_str(env, obj, "sample_fmt", f->sample_fmt);
  set_i32(env, obj, "sample_rate", f->sample_rate);
  set_i32(env, obj, "channels", f->channels);
  set_str(env, obj, "channel_layout", f->channel_layout);
  set_i32(env, obj, "nb_samples", f->nb_samples);
  set_str(env, obj, "checksum", f->checksum);
}

static void set_stats(napi_env env, napi_value obj, const struct decode_stats *s) {
  set_i64(env, obj, "window_min_us", s->window_min_us);
  set_i64(env, obj, "window_max_us", s->window_max_us);
  set_i64(env, obj, "peak_buffered_us", s->peak_buffered_us);
  set_i64(env, obj, "dropped_nonkey", s->dropped_nonkey);
  set_i32(env, obj, "shrank", s->shrank);
  set_i32(env, obj, "fell_back", s->fell_back);   /* task 2.3's fallback event, reported once */
}

/* decodeStream(url, streamIndex, windowMinS, windowMaxS, cap) — the two verifications task 2.2
 * names: a wide-open window (0/0, no ceiling) so the frame sequence is the decoder's own and
 * can be compared to the reference tool's, and a small one so the queue genuinely overflows
 * and the shrink is observable.  Window in SECONDS, because that is the unit the spec uses. */
static napi_value decodeStream(napi_env env, napi_callback_info info) {
  #define NARG 6
  napi_value argv[NARG];
  size_t argc = NARG;
  char url[1024], err[256];
  double mn, mx;
  int32_t idx;
  uint32_t cap, i;
  int use_hw = 0;
  struct decode_result *r;
  napi_value out, arr, item, stats;

  /* Five required, the sixth (useHw) optional — the existing five-arg callers must keep
   * working, and the spec's default is software, so an absent useHw is 0, not an error. */
  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < NARG - 1) {
    napi_throw_error(env, NULL, "decodeStream(url, streamIndex, windowMinS, windowMaxS, cap[, useHw])");
    return NULL;
  }
  if (!arg_str(env, argv, 0, url, sizeof url)) {
    napi_throw_error(env, NULL, "decodeStream: url must be a string");
    return NULL;
  }
  if (napi_get_value_int32(env, argv[1], &idx) != napi_ok ||
      napi_get_value_double(env, argv[2], &mn) != napi_ok ||
      napi_get_value_double(env, argv[3], &mx) != napi_ok ||
      napi_get_value_uint32(env, argv[4], &cap) != napi_ok) {
    napi_throw_error(env, NULL, "decodeStream: streamIndex, windowMinS, windowMaxS, cap must be numbers");
    return NULL;
  }
  if (argc >= NARG && argv[5] != NULL) {
    bool b = false;
    if (napi_get_value_bool(env, argv[5], &b) == napi_ok)
      use_hw = b ? 1 : 0;
    /* not a bool (undefined, say) — the default stands: software */
  }

  /* ~20 KB, and decode.h says callers on small stacks should heap-allocate it.  This is a NAPI
   * callback on the JS thread — exactly the stack worth not spending it on. */
  r = malloc(sizeof *r);
  if (!r) {
    napi_throw_error(env, NULL, "out of memory");
    return NULL;
  }

  if (decode_stream(url, (int)idx, mn, mx, cap, use_hw, r, err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "decode %{public}s[%{public}d]: %{public}s",
                 url, idx, err);
    napi_throw_error(env, NULL, err[0] ? err : "decode failed");
    free(r);
    return NULL;
  }

  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "decode %{public}s[%{public}d]: %{public}u frames, window %{public}lld us, "
               "peak %{public}lld us, dropped %{public}lld",
               url, idx, r->nb_frames, r->stats.window_max_us, r->stats.peak_buffered_us,
               r->stats.dropped_nonkey);

  napi_create_object(env, &out);
  napi_create_object(env, &stats);
  set_stats(env, stats, &r->stats);
  napi_set_named_property(env, out, "stats", stats);

  napi_create_array_with_length(env, r->nb_frames, &arr);
  for (i = 0; i < r->nb_frames; i++) {
    napi_create_object(env, &item);
    set_i32(env, item, "n", (int32_t)i);
    set_frame(env, item, &r->frames[i]);
    napi_set_element(env, arr, i, item);
  }
  napi_set_named_property(env, out, "frames", arr);

  set_i32(env, out, "nb_frames", (int32_t)r->nb_frames);
  set_i32(env, out, "stream_index", idx);

  free(r);
  return out;
  #undef NARG
}

/* hwProbe() — the capability ladder (moved to the @cy/harmonyos-hwdecode package; this
 * marshals its answer).  Runs create/setcallback/configure/prepare/start for AVC, HEVC, AV1
 * and VP9 on this device and reports each step's result.  No arguments — the question is
 * about the device, not about a caller's choice.  If the hardware decode package is not
 * installed every ladder answers failed at create with -1 steps (the package is absent). */
static napi_value hwProbe(napi_env env, napi_callback_info info) {
  enum { HWPROBE_STEPS = 5, HWPROBE_CODECS = 4 };
  static const char *const STEPS[HWPROBE_STEPS] = {
    "create", "setcallback", "configure", "prepare", "start"
  };
  static const char *const KEYS[HWPROBE_CODECS] = { "avc", "hevc", "av1", "vp9" };
  static const char *const MIMES[HWPROBE_CODECS] = {
    "video/avc", "video/hevc", "video/av1", "video/vp9"
  };
  const struct cyhw_api *api = hw_api();
  napi_value out, codec_obj, arr, item;
  int c, i;

  (void)info;
  napi_create_object(env, &out);
  for (c = 0; c < HWPROBE_CODECS; c++) {
    int step[HWPROBE_STEPS] = { -1, -1, -1, -1, -1 };
    int failed_at = 0;
    if (api && api->probe)
      api->probe(c, step, &failed_at);
    if (failed_at < 0)
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "hwprobe %{public}s: LADDER PASSED", MIMES[c]);
    else
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "hwprobe %{public}s: failed at %{public}s (step %{public}d)%{public}s",
                   MIMES[c], STEPS[failed_at >= 0 && failed_at < HWPROBE_STEPS ? failed_at : 0],
                   failed_at, api ? "" : " — hwdecode package not loaded");
    for (i = 0; i < HWPROBE_STEPS; i++)
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "hwprobe   %{public}s = %{public}d",
                   STEPS[i], step[i]);

    napi_create_object(env, &codec_obj);
    set_str(env, codec_obj, "mime", (char *)MIMES[c]);
    napi_create_array_with_length(env, HWPROBE_STEPS, &arr);
    for (i = 0; i < HWPROBE_STEPS; i++) {
      napi_create_object(env, &item);
      set_str(env, item, "step", (char *)STEPS[i]);
      set_i32(env, item, "result", step[i]);
      napi_set_element(env, arr, i, item);
    }
    napi_set_named_property(env, codec_obj, "steps", arr);
    set_i32(env, codec_obj, "failed_at", failed_at);
    napi_set_named_property(env, out, KEYS[c], codec_obj);
  }
  return out;
}

/* renderProbe() — task 2.4's spike.  Runs renderprobe.h's dlopen-first EGL chain on this device
 * and reports each step; the hilog line is the answer the test is really after.  No arguments —
 * the question is about the device, not about a caller's choice. */
static napi_value renderProbe(napi_env env, napi_callback_info info) {
  struct renderprobe_result r;
  napi_value out;

  (void)info;
  renderprobe_run(&r);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "renderprobe dlopen egl=%{public}d gles2=%{public}d nw=%{public}d | init=%{public}d "
               "(%{public}d.%{public}d) cfg=%{public}d pbuf=%{public}d ctx=%{public}d | "
               "gl '%{public}s' vendor '%{public}s' renderer '%{public}s' | readback=%{public}d "
               "err=%{public}d vp=%{public}s | %{public}s",
               r.dlopen_egl, r.dlopen_gles2, r.dlopen_nativewindow, r.egl_initialize,
               r.egl_major, r.egl_minor, r.choose_config, r.pbuffer, r.context,
               r.gl_version, r.gl_vendor, r.gl_renderer, r.clear_readback_ok,
               r.gl_error_after_clear, r.viewport_str,
               r.note[0] ? r.note : "walked the whole chain");

  napi_create_object(env, &out);
  set_i32(env, out, "dlopen_egl", r.dlopen_egl);
  set_i32(env, out, "dlopen_gles2", r.dlopen_gles2);
  set_i32(env, out, "dlopen_nativewindow", r.dlopen_nativewindow);
  set_i32(env, out, "egl_initialize", r.egl_initialize);
  set_i32(env, out, "egl_major", r.egl_major);
  set_i32(env, out, "egl_minor", r.egl_minor);
  set_i32(env, out, "choose_config", r.choose_config);
  set_i32(env, out, "pbuffer", r.pbuffer);
  set_i32(env, out, "context", r.context);
  set_str(env, out, "gl_version", r.gl_version);
  set_str(env, out, "gl_vendor", r.gl_vendor);
  set_str(env, out, "gl_renderer", r.gl_renderer);
  set_i32(env, out, "clear_readback_ok", r.clear_readback_ok);
  set_i32(env, out, "gl_error_after_clear", r.gl_error_after_clear);
  set_str(env, out, "viewport_str", r.viewport_str);
  set_str(env, out, "note", r.note);
  return out;
}

/* Task 2.4's surface binding and playback controls — the demo page's buttons.  These follow the
 * file's existing convention: they throw on failure and the ArkTS side try/catches (the demo's
 * probe buttons already do).  xcomp.c owns the register path, playback.c the rest; the picture on
 * the emulator IS the test (the probe proved this device rasterizes — see the EGL memory).
 *
 * mode is the HAR's exported RENDER_MODE_* constants — the same three as render_gles.h's. */
static napi_value registerXComponent(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  size_t argc = 3;
  char err[256];

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 3) {
    napi_throw_error(env, NULL, "registerXComponent(surfaceId, width, height)");
    return NULL;
  }
  if (xcomp_register(env, argv[0], argv[1], argv[2], err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "registerXComponent: %{public}s", err);
    napi_throw_error(env, NULL, err[0] ? err : "register failed");
  }
  return NULL;
}

static napi_value playVideo(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  size_t argc = 3;
  char url[1024], err[256];
  int32_t idx, mode;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 3) {
    napi_throw_error(env, NULL, "playVideo(url, streamIndex, mode)");
    return NULL;
  }
  if (!arg_str(env, argv, 0, url, sizeof url)) {
    napi_throw_error(env, NULL, "playVideo: url must be a string");
    return NULL;
  }
  if (napi_get_value_int32(env, argv[1], &idx) != napi_ok ||
      napi_get_value_int32(env, argv[2], &mode) != napi_ok) {
    napi_throw_error(env, NULL, "playVideo: streamIndex and mode must be numbers");
    return NULL;
  }
  if (playback_start(url, (int)idx, (int)mode, err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "playVideo: %{public}s", err);
    napi_throw_error(env, NULL, err[0] ? err : "playback failed");
  }
  return NULL;
}

static napi_value setMode(napi_env env, napi_callback_info info) {
  napi_value argv[1];
  size_t argc = 1;
  int32_t mode;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1 ||
      napi_get_value_int32(env, argv[0], &mode) != napi_ok) {
    napi_throw_error(env, NULL, "setMode(mode)");
    return NULL;
  }
  playback_set_mode((int)mode);
  return NULL;
}

/* Task 4.4 (D-ux7): the per-instance mode verb + its reader.  The legacy setMode reaches the
 * owner's renderer only (xcomp's slot 0); setModeH scopes the change to the instance's own
 * handle — the field survives unbind, the renderer is re-fed on bind.  modeH answers the
 * instance's current mode (-1 = no such instance). */
static napi_value setModeH(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  int32_t handle, mode;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 2 || napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_int32(env, argv[1], &mode) != napi_ok) {
    napi_throw_error(env, NULL, "setModeH(handle: number, mode: number)");
    return NULL;
  }
  playback_set_mode_h(handle, mode);
  return NULL;
}

static napi_value modeH(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_value out;
  int32_t handle;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1 || napi_get_value_int32(env, argv[0], &handle) != napi_ok) {
    napi_throw_error(env, NULL, "modeH(handle: number)");
    return NULL;
  }
  napi_create_int32(env, playback_mode_h(handle), &out);
  return out;
}

static napi_value stopVideo(napi_env env, napi_callback_info info) {
  (void)info;
  playback_stop();   /* joins the playback thread — a local file never blocks long there */
  return NULL;
}

/* Task 2.6's spike — see audiospike.h for the question.  Runs ~2 s on the JS thread
 * (the start -> sample window); the demo button and the suite both tolerate that. */
static napi_value audioSpike(napi_env env, napi_callback_info info) {
  struct audiospike_result r;
  napi_value out;

  (void)info;
  audiospike_run(&r);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "audiospike builder=%{public}d rate=%{public}d ch=%{public}d fmt=%{public}d "
               "enc=%{public}d frame=%{public}d cb=%{public}d info=%{public}d gen=%{public}d "
               "start=%{public}d seen=%{public}d ts=%{public}d pos=%{public}lld ns=%{public}lld "
               "under=%{public}d stop=%{public}d rel=%{public}d | %{public}s",
               r.builder_create, r.set_sampling_rate, r.set_channel_count, r.set_sample_format,
               r.set_encoding_type, r.set_frame_size, r.set_write_callback, r.set_renderer_info,
               r.generate_renderer, r.start, r.callbacks_seen, r.get_timestamp,
               r.frame_position, r.timestamp_ns, r.underflow_count, r.stop, r.release,
               r.note[0] ? r.note : "walked the whole chain");

  napi_create_object(env, &out);
  set_i32(env, out, "builder_create", r.builder_create);
  set_i32(env, out, "set_sampling_rate", r.set_sampling_rate);
  set_i32(env, out, "set_channel_count", r.set_channel_count);
  set_i32(env, out, "set_sample_format", r.set_sample_format);
  set_i32(env, out, "set_encoding_type", r.set_encoding_type);
  set_i32(env, out, "set_frame_size", r.set_frame_size);
  set_i32(env, out, "set_write_callback", r.set_write_callback);
  set_i32(env, out, "set_renderer_info", r.set_renderer_info);
  set_i32(env, out, "generate_renderer", r.generate_renderer);
  set_i32(env, out, "start", r.start);
  set_i32(env, out, "callbacks_seen", r.callbacks_seen);
  set_i32(env, out, "get_timestamp", r.get_timestamp);
  set_i64(env, out, "frame_position", r.frame_position);
  set_i64(env, out, "timestamp_ns", r.timestamp_ns);
  set_i32(env, out, "underflow_count", r.underflow_count);
  set_i32(env, out, "stop", r.stop);
  set_i32(env, out, "release", r.release);
  set_str(env, out, "note", r.note);
  return out;
}

/* Task 2.6: speed control — [0.5, 2.0], the range the settings discussion settled on.
 * Sonic's pair on the audio path; pace division when there is no audio. */
static napi_value setSpeed(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  double rate = 1.0;
  if (argc < 1 || napi_get_value_double(env, argv[0], &rate) != napi_ok) {
    napi_throw_error(env, NULL, "setSpeed(rate: number) - rate in [0.5, 2.0]");
    return NULL;
  }
  if (rate < 0.5 || rate > 2.0) {
    napi_throw_error(env, NULL, "setSpeed: rate out of range [0.5, 2.0]");
    return NULL;
  }
  playback_set_speed(rate);
  return NULL;
}

/* Task 2.6: the two clocks — the sync measurement's primitives (playback.h).  The
 * 10-minute 2x run samples these and asserts |diff| < 100 ms throughout. */
static napi_value clocks(napi_env env, napi_callback_info info) {
  long long audio_us = -1, video_us = -1;
  napi_value out;

  (void)info;
  playback_clocks(&audio_us, &video_us);
  napi_create_object(env, &out);
  set_i64(env, out, "audio_us", audio_us);
  set_i64(env, out, "video_us", video_us);
  return out;
}

/* Task 3.1's panel status — the progress bar's three numbers (see playback.h for what each
 * one honestly is).  Marshals; the thing under test is playback.c's status read. */
static napi_value playbackStatus(napi_env env, napi_callback_info info) {
  long long position_us = -1, buffered_us = -1, duration_us = -1;
  long long drawn = -1, dropped = -1;
  napi_value out;

  (void)info;
  playback_status(&position_us, &buffered_us, &duration_us);
  napi_create_object(env, &out);
  set_i64(env, out, "position_us", position_us);
  set_i64(env, out, "buffered_us", buffered_us);
  set_i64(env, out, "duration_us", duration_us);
  /* fix-4k-hevc-playback D2: the same counters statusH carries — handle 0 resolves to the
   * legacy default instance, so the legacy route stops hiding "playing with zero frames". */
  playback_counters_h(0, &drawn, &dropped);
  set_i64(env, out, "frames_drawn", drawn);
  set_i64(env, out, "frames_dropped", dropped);
  return out;
}

/* Task 3.2's gesture verbs — thin marshals; the semantics (and the thread that performs the
 * seek) are playback.h's.  Fire-and-forget: the panel polls playbackStatus to see the result. */
static napi_value seekTo(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  int64_t us;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1 || napi_get_value_int64(env, argv[0], &us) != napi_ok) {
    napi_throw_error(env, NULL, "seekTo(targetUs: number) - absolute media time, microseconds");
    return NULL;
  }
  playback_seek((long long)us);
  return NULL;
}

static napi_value setVolume(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  double vol;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1 || napi_get_value_double(env, argv[0], &vol) != napi_ok) {
    napi_throw_error(env, NULL, "setVolume(vol: number) - vol in [0, 1]");
    return NULL;
  }
  playback_set_volume(vol);
  return NULL;
}

/* Task 3.3's audio-track switch — the data-driven panel's track entries drive this (the host's
 * callbacks, not panel constants).  Fire-and-forget like the gesture verbs; the thread rules
 * and the renderer-format constraint are playback.h's / audio.h's. */
static napi_value selectAudioTrack(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  int32_t idx;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1 || napi_get_value_int32(env, argv[0], &idx) != napi_ok) {
    napi_throw_error(env, NULL, "selectAudioTrack(streamIndex: number) - the avformat index of an audio stream");
    return NULL;
  }
  playback_select_audio_track(idx);
  return NULL;
}

/* Task 4.1 (D10): the instance registry + the surface lifecycle. */
static napi_value createInstance(napi_env env, napi_callback_info info) {
  (void)info;
  napi_value out;
  napi_create_int32(env, playback_create(), &out);
  return out;
}

/* Task 4.1's baseline counter (the 100-recycle-cycle test). */
static napi_value rendererCount(napi_env env, napi_callback_info info) {
  (void)info;
  napi_value out;
  napi_create_int32(env, xcomp_renderer_count(), &out);
  return out;
}

static napi_value bindSurface(napi_env env, napi_callback_info info) {
  size_t argc = 4;
  napi_value argv[4];
  int32_t handle, w = 0, h = 0;
  char id_str[64];
  size_t got = 0;
  char err[128];

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 4 || napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_string_utf8(env, argv[1], id_str, sizeof id_str, &got) != napi_ok || !got ||
      napi_get_value_int32(env, argv[2], &w) != napi_ok ||
      napi_get_value_int32(env, argv[3], &h) != napi_ok) {
    napi_throw_error(env, NULL, "bindSurface(handle: number, surfaceId: string, width: number, height: number)");
    return NULL;
  }
  if (playback_bind(handle, id_str, w, h, err, sizeof err) != 0) {
    napi_throw_error(env, NULL, err);
    return NULL;
  }
  return NULL;
}

/* Surface resize (fullscreen / rotation / window resize, 2026-12-22): the XComponent's pixel
 * size changed while the handle is bound — the renderer refits its viewport and aspect math. */
static napi_value resizeSurface(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value argv[3];
  int32_t handle = 0, w = 0, h = 0;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 3 || napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_int32(env, argv[1], &w) != napi_ok ||
      napi_get_value_int32(env, argv[2], &h) != napi_ok) {
    napi_throw_error(env, NULL, "resizeSurface(handle: number, width: number, height: number)");
    return NULL;
  }
  if (playback_resize(handle, w, h) != 0) {
    napi_throw_error(env, NULL, "resizeSurface: no bound surface for this handle");
    return NULL;
  }
  return NULL;
}

static napi_value unbind(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  int32_t handle;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1 || napi_get_value_int32(env, argv[0], &handle) != napi_ok) {
    napi_throw_error(env, NULL, "unbind(handle: number)");
    return NULL;
  }
  playback_unbind(handle);
  return NULL;
}

/* Task 4.1: the per-instance lifecycle + the survival-boundary verbs.  Same shapes as the
 * legacy entries, handle first (the .d.ts states the contract). */
#define H_HANDLE1(call) \
  size_t argc = 1; \
  napi_value argv[1]; \
  int32_t handle; \
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL); \
  if (argc < 1 || napi_get_value_int32(env, argv[0], &handle) != napi_ok) { \
    napi_throw_error(env, NULL, "handle: number expected"); \
    return NULL; \
  } \
  call; \
  return NULL;

static napi_value pauseH(napi_env env, napi_callback_info info) { H_HANDLE1(playback_pause_h(handle)); }
static napi_value resumeH(napi_env env, napi_callback_info info) { H_HANDLE1(playback_resume_h(handle)); }
static napi_value stopH(napi_env env, napi_callback_info info) { H_HANDLE1(playback_stop_h(handle)); }
static napi_value destroyH(napi_env env, napi_callback_info info) { H_HANDLE1(playback_destroy(handle)); }

/* Task 5.3: the optional last argument every prepare entry takes —
 * { user?: string, password?: string, verifyHost?: boolean }.
 *
 * Why an object and not a set of extra positional strings: a caller that gets the order wrong
 * would silently send the password as the user name.  An unknown shape is a thrown error, and
 * a typo in a key name must not quietly mean "anonymous" either — that is why a non-object
 * here is refused instead of ignored. */
struct napi_media_opts {
  struct demux_media_options mo;
  char user[128];
  char password[128];
  char known_hosts[512];
};

static int read_opt_string(napi_env env, napi_value obj, const char *key,
                           char *dst, size_t n, char *err, size_t errlen) {
  napi_value v;
  napi_valuetype t = napi_undefined;
  bool has = false;
  size_t len = 0;

  dst[0] = '\0';
  if (napi_has_named_property(env, obj, key, &has) != napi_ok || !has)
    return 0;
  if (napi_get_named_property(env, obj, key, &v) != napi_ok ||
      napi_typeof(env, v, &t) != napi_ok)
    return 0;
  if (t == napi_undefined || t == napi_null)
    return 0;
  if (t != napi_string) {
    snprintf(err, errlen, "options.%s must be a string", key);
    return -1;
  }
  if (napi_get_value_string_utf8(env, v, dst, n, &len) != napi_ok) {
    snprintf(err, errlen, "options.%s is not a readable string", key);
    return -1;
  }
  if (len >= n) {
    snprintf(err, errlen, "options.%s is longer than %d bytes", key, (int)n - 1);
    return -1;
  }
  return 1;
}

/* 1 = something to inject (pass &o->mo down), 0 = nothing (pass NULL),
 * -1 = refused, reason in err. */
static int read_media_opts(napi_env env, napi_value v, struct napi_media_opts *o,
                           char *err, size_t errlen) {
  napi_valuetype t = napi_undefined;
  napi_value hv;
  bool has = false;
  int r;

  memset(o, 0, sizeof *o);
  if (!v || napi_typeof(env, v, &t) != napi_ok || t == napi_undefined || t == napi_null)
    return 0;
  if (t != napi_object) {
    snprintf(err, errlen, "options must be { user?, password?, verifyHost? }");
    return -1;
  }
  if ((r = read_opt_string(env, v, "user", o->user, sizeof o->user, err, errlen)) < 0 ||
      (r = read_opt_string(env, v, "password", o->password, sizeof o->password, err, errlen)) < 0 ||
      (r = read_opt_string(env, v, "knownHosts", o->known_hosts, sizeof o->known_hosts, err, errlen)) < 0)
    return r;

  if (napi_has_named_property(env, v, "verifyHost", &has) == napi_ok && has &&
      napi_get_named_property(env, v, "verifyHost", &hv) == napi_ok) {
    napi_valuetype ht = napi_undefined;
    napi_typeof(env, hv, &ht);
    if (ht == napi_boolean) {
      bool b = false;
      napi_get_value_bool(env, hv, &b);
      o->mo.verify_host = b ? 1 : 0;
    } else if (ht != napi_undefined && ht != napi_null) {
      snprintf(err, errlen, "options.verifyHost must be a boolean");
      return -1;
    }
  }

  if (o->password[0] && !o->user[0]) {
    snprintf(err, errlen, "options.password was given without options.user");
    return -1;
  }
  o->mo.user = o->user[0] ? o->user : NULL;
  o->mo.password = o->password[0] ? o->password : NULL;
  o->mo.known_hosts = o->known_hosts[0] ? o->known_hosts : NULL;
  if (!o->mo.user && !o->mo.verify_host)
    return 0;
  return 1;
}

static napi_value prepareH(napi_env env, napi_callback_info info) {
  size_t argc = 4;
  napi_value argv[4];
  int32_t handle, idx = 0;
  char url[512];
  size_t got = 0;
  char err[256];
  struct napi_media_opts opts;
  int with_opts;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 2 || napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_string_utf8(env, argv[1], url, sizeof url, &got) != napi_ok || !got) {
    napi_throw_error(env, NULL, "prepareH(handle: number, url: string, streamIndex?: number, options?: MediaOptions)");
    return NULL;
  }
  if (argc > 2)
    napi_get_value_int32(env, argv[2], &idx);
  with_opts = read_media_opts(env, argc > 3 ? argv[3] : NULL, &opts, err, sizeof err);
  if (with_opts < 0) {
    napi_throw_error(env, NULL, err);
    return NULL;
  }
  if (playback_prepare_h(handle, url, idx, with_opts ? &opts.mo : NULL, err, sizeof err) != 0) {
    napi_throw_error(env, NULL, err);
    return NULL;
  }
  return NULL;
}

/* Task 6.3b: the open off the JS thread.  Same arguments as prepare/prepareH; the ANSWER is
 * the event bridge's ("prepared" / "error"), so only a refusal to START throws here.  A
 * caller that wants the answer at the call site keeps using prepare/prepareH. */
static napi_value prepareAsync(napi_env env, napi_callback_info info) {
  char err[256];
  size_t argc = 3;
  napi_value argv[3];
  char *url = NULL;
  size_t len = 0;
  int32_t idx = 0;
  struct napi_media_opts opts;
  int with_opts;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1 ||
      napi_get_value_string_utf8(env, argv[0], NULL, 0, &len) != napi_ok ||
      (argc > 1 && napi_get_value_int32(env, argv[1], &idx) != napi_ok)) {
    napi_throw_error(env, NULL, "prepareAsync(url, streamIndex?, options?)");
    return NULL;
  }
  with_opts = read_media_opts(env, argc > 2 ? argv[2] : NULL, &opts, err, sizeof err);
  if (with_opts < 0) {
    napi_throw_error(env, NULL, err);
    return NULL;
  }
  url = malloc(len + 1);
  if (!url || napi_get_value_string_utf8(env, argv[0], url, len + 1, &len) != napi_ok) {
    free(url);
    napi_throw_error(env, NULL, "prepareAsync: url must be a string");
    return NULL;
  }
  if (playback_prepare_async(0, url, (int)idx, with_opts ? &opts.mo : NULL, err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "prepareAsync: %{public}s", err);
    napi_throw_error(env, NULL, err[0] ? err : "prepareAsync failed");
  }
  free(url);
  return NULL;
}

static napi_value prepareAsyncH(napi_env env, napi_callback_info info) {
  char err[256];
  size_t argc = 4;
  napi_value argv[4];
  char *url = NULL;
  size_t len = 0;
  int32_t handle, idx = 0;
  struct napi_media_opts opts;
  int with_opts;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 2 ||
      napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_string_utf8(env, argv[1], NULL, 0, &len) != napi_ok ||
      (argc > 2 && napi_get_value_int32(env, argv[2], &idx) != napi_ok)) {
    napi_throw_error(env, NULL, "prepareAsyncH(handle: number, url: string, streamIndex?: number, options?: MediaOptions)");
    return NULL;
  }
  with_opts = read_media_opts(env, argc > 3 ? argv[3] : NULL, &opts, err, sizeof err);
  if (with_opts < 0) {
    napi_throw_error(env, NULL, err);
    return NULL;
  }
  url = malloc(len + 1);
  if (!url || napi_get_value_string_utf8(env, argv[1], url, len + 1, &len) != napi_ok) {
    free(url);
    napi_throw_error(env, NULL, "prepareAsyncH: url must be a string");
    return NULL;
  }
  if (playback_prepare_async(handle, url, (int)idx, with_opts ? &opts.mo : NULL, err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "prepareAsyncH: %{public}s", err);
    napi_throw_error(env, NULL, err[0] ? err : "prepareAsyncH failed");
  }
  free(url);
  return NULL;
}

static napi_value cancelPrepare(napi_env env, napi_callback_info info) { H_HANDLE1(playback_cancel_prepare(handle)); }

static napi_value isPreparing(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1], out;
  int32_t handle;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1 || napi_get_value_int32(env, argv[0], &handle) != napi_ok) {
    napi_throw_error(env, NULL, "isPreparing(handle: number)");
    return NULL;
  }
  napi_get_boolean(env, playback_is_preparing(handle) != 0, &out);
  return out;
}

static napi_value playH(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  int32_t handle;
  char err[256];

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1 || napi_get_value_int32(env, argv[0], &handle) != napi_ok) {
    napi_throw_error(env, NULL, "playH(handle: number)");
    return NULL;
  }
  if (playback_play_h(handle, err, sizeof err) != 0) {
    napi_throw_error(env, NULL, err);
    return NULL;
  }
  return NULL;
}

static napi_value setSpeedH(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  int32_t handle;
  double v;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 2 || napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_double(env, argv[1], &v) != napi_ok) {
    napi_throw_error(env, NULL, "setSpeedH(handle: number, rate: number)");
    return NULL;
  }
  playback_set_speed_h(handle, v);
  return NULL;
}

static napi_value setVolumeH(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  int32_t handle;
  double v;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 2 || napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_double(env, argv[1], &v) != napi_ok) {
    napi_throw_error(env, NULL, "setVolumeH(handle: number, vol: number)");
    return NULL;
  }
  playback_set_volume_h(handle, v);
  return NULL;
}

static napi_value seekH(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  int32_t handle;
  int64_t t;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 2 || napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_int64(env, argv[1], &t) != napi_ok) {
    napi_throw_error(env, NULL, "seekH(handle: number, targetUs: number)");
    return NULL;
  }
  playback_seek_h(handle, (long long)t);
  return NULL;
}

static napi_value selectAudioTrackH(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  int32_t handle, idx;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 2 || napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_int32(env, argv[1], &idx) != napi_ok) {
    napi_throw_error(env, NULL, "selectAudioTrackH(handle: number, streamIndex: number)");
    return NULL;
  }
  playback_select_audio_track_h(handle, idx);
  return NULL;
}

static napi_value selectSubtitleTrackH(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  int32_t handle, idx;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 2 || napi_get_value_int32(env, argv[0], &handle) != napi_ok ||
      napi_get_value_int32(env, argv[1], &idx) != napi_ok) {
    napi_throw_error(env, NULL, "selectSubtitleTrackH(handle: number, streamIndex: number)");
    return NULL;
  }
  playback_select_subtitle_track_h(handle, idx);
  return NULL;
}

static napi_value statusH(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1], out, v;
  int32_t handle;
  long long pos = -1, buf = -1, dur = -1, drawn = -1, dropped = -1;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1 || napi_get_value_int32(env, argv[0], &handle) != napi_ok) {
    napi_throw_error(env, NULL, "statusH(handle: number)");
    return NULL;
  }
  playback_status_h(handle, &pos, &buf, &dur);
  napi_create_object(env, &out);
  napi_create_int64(env, pos, &v); napi_set_named_property(env, out, "position_us", v);
  napi_create_int64(env, buf, &v); napi_set_named_property(env, out, "buffered_us", v);
  napi_create_int64(env, dur, &v); napi_set_named_property(env, out, "duration_us", v);
  /* Task 4.4: the sync counters — the spec's criterion reads these, not the screen. */
  playback_counters_h(handle, &drawn, &dropped);
  napi_create_int64(env, drawn, &v); napi_set_named_property(env, out, "frames_drawn", v);
  napi_create_int64(env, dropped, &v); napi_set_named_property(env, out, "frames_dropped", v);
  return out;
}

/* Task 3.6: the subtitle switch — the same shape, the .d.ts states the contract (-2 = off). */
static napi_value selectSubtitleTrack(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  int32_t idx;

  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1 || napi_get_value_int32(env, argv[0], &idx) != napi_ok) {
    napi_throw_error(env, NULL, "selectSubtitleTrack(streamIndex: number) - the avformat index of a subtitle stream, or -2 for off");
    return NULL;
  }
  playback_select_subtitle_track(idx);
  return NULL;
}

/* ---- Task 2.7: the event bridge and the lifecycle ---- */

/* D7: native -> ArkTS events ride a threadsafe function (the same shape as the rgb bridge
 * above).  The state machine itself lives in ArkTS (D9); native reports "completed" at EOF
 * and the error edge stays synchronous — the caller asked for it and can carry it there. */
typedef struct { char type[32]; int code; char msg[256]; long long start_us, end_us;
                 int instance; } evt_pkt;
static napi_threadsafe_function g_evt_tsfn;

static void evt_call_js(napi_env env, napi_value js_cb, void *context, void *data) {
  evt_pkt *pkt = (evt_pkt *)data;
  napi_value obj, v, global, argv[1];

  (void)context;
  if (!js_cb) { free(pkt); return; }
  napi_create_object(env, &obj);
  napi_create_string_utf8(env, pkt->type, NAPI_AUTO_LENGTH, &v);
  napi_set_named_property(env, obj, "type", v);
  napi_create_int32(env, pkt->code, &v);
  napi_set_named_property(env, obj, "code", v);
  napi_create_string_utf8(env, pkt->msg, NAPI_AUTO_LENGTH, &v);
  napi_set_named_property(env, obj, "message", v);
  napi_create_int64(env, pkt->start_us, &v);              /* task 3.6: the display window */
  napi_set_named_property(env, obj, "start_us", v);
  napi_create_int64(env, pkt->end_us, &v);
  napi_set_named_property(env, obj, "end_us", v);
  napi_create_int32(env, pkt->instance, &v);            /* task 4.1: the routing field */
  napi_set_named_property(env, obj, "instance", v);
  argv[0] = obj;
  napi_get_global(env, &global);
  napi_call_function(env, global, js_cb, 1, argv, NULL);
  free(pkt);   /* the event carries no buffer payload — free once the JS call returns */
}

/* Runs on the playback thread — enqueue and go, never block the pipeline (the rgb sink's
 * rule, same reason). */
static void playback_event(const char *event, int code, const char *msg,
                           long long start_us, long long end_us, int instance) {
  evt_pkt *pkt;

  if (!g_evt_tsfn)
    return;
  pkt = malloc(sizeof *pkt);
  if (!pkt)
    return;
  snprintf(pkt->type, sizeof pkt->type, "%s", event);
  pkt->code = code;
  snprintf(pkt->msg, sizeof pkt->msg, "%s", msg ? msg : "");
  pkt->start_us = start_us;
  pkt->end_us = end_us;
  pkt->instance = instance;   /* task 4.1: the ArkTS side routes by this */
  if (napi_call_threadsafe_function(g_evt_tsfn, pkt, napi_tsfn_nonblocking) != napi_ok)
    free(pkt);   /* queue full or closed — drop the event */
}

static napi_value setEventCallback(napi_env env, napi_callback_info info) {
  napi_value argv[1], resource_name;
  size_t argc = 1;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1) {
    napi_throw_error(env, NULL, "setEventCallback(fn)");
    return NULL;
  }
  if (g_evt_tsfn) {
    napi_release_threadsafe_function(g_evt_tsfn, napi_tsfn_release);
    g_evt_tsfn = NULL;
  }
  napi_create_string_utf8(env, "cyplayer_events", NAPI_AUTO_LENGTH, &resource_name);
  if (napi_create_threadsafe_function(env, argv[0], NULL, resource_name, 0, 1, NULL, NULL, NULL,
                                      evt_call_js, &g_evt_tsfn) != napi_ok) {
    napi_throw_error(env, NULL, "setEventCallback: threadsafe function failed");
    return NULL;
  }
  playback_set_event_cb(playback_event);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "event bridge up");
  return NULL;
}

/* The lifecycle, named for the desc table (the C names carry a napi_ prefix because POSIX
 * owns bare pause()).  prepare/play throw with the reason on failure — the ArkTS state
 * machine catches and takes the error edge with it; pause/resume/stop are void because
 * there is nothing to report on them. */
static napi_value napi_prepare(napi_env env, napi_callback_info info) {
  char err[256];
  size_t argc = 3;
  napi_value argv[3];
  const char *url;
  int32_t idx = 0;
  size_t len;
  struct napi_media_opts opts;
  int with_opts;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1 ||
      napi_get_value_string_utf8(env, argv[0], NULL, 0, &len) != napi_ok ||
      (argc > 1 && napi_get_value_int32(env, argv[1], &idx) != napi_ok)) {
    napi_throw_error(env, NULL, "prepare(url, streamIndex?, options?)");
    return NULL;
  }
  with_opts = read_media_opts(env, argc > 2 ? argv[2] : NULL, &opts, err, sizeof err);
  if (with_opts < 0) {
    napi_throw_error(env, NULL, err);
    return NULL;
  }
  url = malloc(len + 1);
  if (!url || napi_get_value_string_utf8(env, argv[0], (char *)url, len + 1, &len) != napi_ok) {
    napi_throw_error(env, NULL, "prepare: url must be a string");
    free((void *)url);
    return NULL;
  }
  if (playback_prepare(url, (int)idx, with_opts ? &opts.mo : NULL, err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "prepare: %{public}s", err);
    napi_throw_error(env, NULL, err[0] ? err : "prepare failed");
  }
  free((void *)url);
  return NULL;
}

static napi_value napi_play(napi_env env, napi_callback_info info) {
  char err[256];

  (void)info;
  if (playback_play(err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "play: %{public}s", err);
    napi_throw_error(env, NULL, err[0] ? err : "play failed");
  }
  return NULL;
}

static napi_value napi_pause(napi_env env, napi_callback_info info) {
  (void)info;
  playback_pause();
  return NULL;
}

static napi_value napi_resume(napi_env env, napi_callback_info info) {
  (void)info;
  playback_resume();
  return NULL;
}

/* ---- Task 2.8: the ffmpeg command-line entry (D7's task queue + the internal lock) ---- */

/* D7's task queue, made literal: the call runs as NAPI async work.  Two reasons, and the
 * second is the one the test leans on.  (1) ffmpeg_main can take seconds — the spec's
 * 转码 use — so it must not run on the JS thread.  (2) A synchronous export would run
 * every call on the single JS thread, so two ArkTS calls could never overlap and the
 * library's internal mutex (ffmain.c) would never see contention; async is what makes
 * the spec's 并发 scenario testable at all.  The execute callback runs on a libuv worker
 * thread; ffmain_run serializes the actual ffmpeg_main calls there.  The Promise resolves
 * with the CLI's exit code (0 = success); it rejects only on our own failures (bad args).
 *
 * argv is the full ffmpeg-style array INCLUDING argv[0] (the program name) — the source
 * project's convention, and the spec's "以 ffmpeg 参数数组调用" taken literally. */
typedef struct {
  int argc;
  char **argv;            /* heap strings, built on the JS thread, freed in complete */
  napi_deferred deferred;
  napi_async_work work;
  int rc;
  char err[256];          /* ffmain_run's own-failure message; empty = ran */
} ffmain_job;

static void ffmain_execute(napi_env env, void *data, void *hint) {
  ffmain_job *j = (ffmain_job *)data;

  (void)env; (void)hint;
  j->rc = ffmain_run(j->argc, j->argv, j->err, sizeof j->err);
}

static void ffmain_complete(napi_env env, napi_status status, void *data) {
  ffmain_job *j = (ffmain_job *)data;
  int i;

  (void)status;
  if (j->err[0]) {
    napi_value msg;
    napi_create_string_utf8(env, j->err, NAPI_AUTO_LENGTH, &msg);
    napi_reject_deferred(env, j->deferred, msg);
  } else {
    napi_value result;
    napi_create_int32(env, j->rc, &result);
    napi_resolve_deferred(env, j->deferred, result);
  }
  for (i = 0; i < j->argc; i++)
    free(j->argv[i]);
  free(j->argv);
  napi_delete_async_work(env, j->work);
  free(j);
}

static napi_value ffmpegCommand(napi_env env, napi_callback_info info) {
  napi_value argv_js[1], promise, resource_name;
  size_t argc_js = 1;
  napi_valuetype ty;
  bool is_arr = false;
  uint32_t n, i;
  ffmain_job *j;

  if (napi_get_cb_info(env, info, &argc_js, argv_js, NULL, NULL) != napi_ok || argc_js < 1 ||
      napi_typeof(env, argv_js[0], &ty) != napi_ok || ty != napi_object ||
      napi_is_array(env, argv_js[0], &is_arr) != napi_ok || !is_arr) {
    napi_throw_error(env, NULL, "ffmpegCommand(args: string[])");
    return NULL;
  }
  napi_get_array_length(env, argv_js[0], &n);
  if (n < 2) {
    napi_throw_error(env, NULL, "ffmpegCommand: need at least [program, one argument]");
    return NULL;
  }

  /* Pass one: validate every element before allocating anything, so the throw paths
   * never have a half-built argv to clean up. */
  for (i = 0; i < n; i++) {
    napi_value item;
    size_t len = 0;
    napi_get_element(env, argv_js[0], i, &item);
    if (napi_typeof(env, item, &ty) != napi_ok || ty != napi_string ||
        napi_get_value_string_utf8(env, item, NULL, 0, &len) != napi_ok || len == 0) {
      napi_throw_error(env, NULL, "ffmpegCommand: every element must be a non-empty string");
      return NULL;
    }
  }

  j = calloc(1, sizeof *j);
  if (!j) {
    napi_throw_error(env, NULL, "out of memory");
    return NULL;
  }
  j->argv = calloc(n, sizeof(char *));
  if (!j->argv) {
    free(j);
    napi_throw_error(env, NULL, "out of memory");
    return NULL;
  }
  j->argc = (int)n;
  for (i = 0; i < n; i++) {
    napi_value item;
    size_t len = 0;
    napi_get_element(env, argv_js[0], i, &item);
    napi_get_value_string_utf8(env, item, NULL, 0, &len);
    j->argv[i] = malloc(len + 1);
    if (!j->argv[i]) {
      uint32_t k;
      for (k = 0; k < i; k++)
        free(j->argv[k]);
      free(j->argv);
      free(j);
      napi_throw_error(env, NULL, "out of memory");
      return NULL;
    }
    napi_get_value_string_utf8(env, item, j->argv[i], len + 1, &len);
  }

  napi_create_promise(env, &j->deferred, &promise);
  napi_create_string_utf8(env, "cyplayer_ffmain", NAPI_AUTO_LENGTH, &resource_name);
  if (napi_create_async_work(env, NULL, resource_name, ffmain_execute, ffmain_complete,
                             j, &j->work) != napi_ok) {
    for (i = 0; i < (uint32_t)j->argc; i++)
      free(j->argv[i]);
    free(j->argv);
    free(j);
    napi_throw_error(env, NULL, "ffmpegCommand: async work failed");
    return NULL;
  }
  napi_queue_async_work(env, j->work);
  return promise;
}

/* Task 2.9: the subtitle decode + parse layer (subtitles.c), exposed so the golden-file test
 * can assert on it from ArkTS — the same arrangement as probeStreams/decodeStream: the thing
 * under test is subtitles.c, this only marshals.  startUs is optional: 0/absent decodes from
 * the top; a value seeks there first (the seek-alignment path — subtitles.h states the
 * measured behavior it matches).  Times are absolute µs; text is parsed and style-stripped. */
static napi_value subtitleEvents(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  size_t argc = 3;
  char url[1024], err[256];
  int32_t stream_index = 0;
  long long start_us = 0;
  struct sub_track tr;
  napi_value out, arr, item;
  unsigned int i;

  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 2) {
    napi_throw_error(env, NULL, "subtitleEvents(url, streamIndex, startUs?)");
    return NULL;
  }
  if (!arg_str(env, argv, 0, url, sizeof url)) {
    napi_throw_error(env, NULL, "subtitleEvents: url must be a string");
    return NULL;
  }
  if (napi_get_value_int32(env, argv[1], &stream_index) != napi_ok) {
    napi_throw_error(env, NULL, "subtitleEvents: streamIndex must be a number");
    return NULL;
  }
  if (argc >= 3) {
    napi_valuetype t;
    int64_t v;
    if (napi_typeof(env, argv[2], &t) == napi_ok && t != napi_undefined &&
        napi_get_value_int64(env, argv[2], &v) == napi_ok)
      start_us = (long long)v;
  }

  if (subtitles_parse(url, stream_index, start_us, &tr, err, sizeof err) != 0) {
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                 "subtitleEvents %{public}s: %{public}s", url, err);
    napi_throw_error(env, NULL, err[0] ? err : "subtitle parse failed");
    return NULL;
  }

  napi_create_object(env, &out);
  set_i32(env, out, "stream_index", stream_index);
  set_str(env, out, "language", tr.language);
  set_i32(env, out, "nb_events", (int32_t)tr.nb_events);

  napi_create_array_with_length(env, tr.nb_events, &arr);
  for (i = 0; i < tr.nb_events; i++) {
    napi_create_object(env, &item);
    set_i64(env, item, "start_us", tr.events[i].start_us);
    set_i64(env, item, "end_us", tr.events[i].end_us);
    set_str(env, item, "text", tr.events[i].text);
    napi_set_element(env, arr, i, item);
  }
  napi_set_named_property(env, out, "events", arr);

  return out;
}

static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
    { "avVersion",    NULL, avVersion,    NULL, NULL, NULL, napi_default, NULL },
    { "depsReport",   NULL, depsReport,   NULL, NULL, NULL, napi_default, NULL },
    { "smbProbe",     NULL, smbProbe,     NULL, NULL, NULL, napi_default, NULL },
    { "probeStreams", NULL, probeStreams, NULL, NULL, NULL, napi_default, NULL },
    { "decodeStream", NULL, decodeStream, NULL, NULL, NULL, napi_default, NULL },
    { "hwProbe",      NULL, hwProbe,      NULL, NULL, NULL, napi_default, NULL },
    { "renderProbe",  NULL, renderProbe,  NULL, NULL, NULL, napi_default, NULL },
    { "audioSpike",   NULL, audioSpike,   NULL, NULL, NULL, napi_default, NULL },
    { "registerXComponent", NULL, registerXComponent, NULL, NULL, NULL, napi_default, NULL },
    { "playVideo",    NULL, playVideo,    NULL, NULL, NULL, napi_default, NULL },
    { "setMode",      NULL, setMode,      NULL, NULL, NULL, napi_default, NULL },
    { "stopVideo",    NULL, stopVideo,    NULL, NULL, NULL, napi_default, NULL },
    { "setRgbFallbackCallback", NULL, setRgbFallbackCallback, NULL, NULL, NULL, napi_default, NULL },
    { "setSpeed",  NULL, setSpeed,  NULL, NULL, NULL, napi_default, NULL },
    { "clocks",    NULL, clocks,    NULL, NULL, NULL, napi_default, NULL },
    { "playbackStatus", NULL, playbackStatus, NULL, NULL, NULL, napi_default, NULL },
    { "seekTo",      NULL, seekTo,      NULL, NULL, NULL, napi_default, NULL },
    { "setVolume",   NULL, setVolume,   NULL, NULL, NULL, napi_default, NULL },
    { "selectAudioTrack", NULL, selectAudioTrack, NULL, NULL, NULL, napi_default, NULL },
    { "selectSubtitleTrack", NULL, selectSubtitleTrack, NULL, NULL, NULL, napi_default, NULL },
    { "createInstance", NULL, createInstance, NULL, NULL, NULL, napi_default, NULL },
    { "rendererCount", NULL, rendererCount, NULL, NULL, NULL, napi_default, NULL },
    { "bindSurface", NULL, bindSurface, NULL, NULL, NULL, napi_default, NULL },
    { "resizeSurface", NULL, resizeSurface, NULL, NULL, NULL, napi_default, NULL },
    { "unbind", NULL, unbind, NULL, NULL, NULL, napi_default, NULL },
    { "prepareH", NULL, prepareH, NULL, NULL, NULL, napi_default, NULL },
    { "prepareAsync", NULL, prepareAsync, NULL, NULL, NULL, napi_default, NULL },
    { "prepareAsyncH", NULL, prepareAsyncH, NULL, NULL, NULL, napi_default, NULL },
    { "cancelPrepare", NULL, cancelPrepare, NULL, NULL, NULL, napi_default, NULL },
    { "isPreparing", NULL, isPreparing, NULL, NULL, NULL, napi_default, NULL },
    { "playH", NULL, playH, NULL, NULL, NULL, napi_default, NULL },
    { "pauseH", NULL, pauseH, NULL, NULL, NULL, napi_default, NULL },
    { "resumeH", NULL, resumeH, NULL, NULL, NULL, napi_default, NULL },
    { "stopH", NULL, stopH, NULL, NULL, NULL, napi_default, NULL },
    { "destroyInstance", NULL, destroyH, NULL, NULL, NULL, napi_default, NULL },
    { "setSpeedH", NULL, setSpeedH, NULL, NULL, NULL, napi_default, NULL },
    { "setModeH",  NULL, setModeH,  NULL, NULL, NULL, napi_default, NULL },
    { "modeH",     NULL, modeH,     NULL, NULL, NULL, napi_default, NULL },
    { "setVolumeH", NULL, setVolumeH, NULL, NULL, NULL, napi_default, NULL },
    { "seekH", NULL, seekH, NULL, NULL, NULL, napi_default, NULL },
    { "selectAudioTrackH", NULL, selectAudioTrackH, NULL, NULL, NULL, napi_default, NULL },
    { "selectSubtitleTrackH", NULL, selectSubtitleTrackH, NULL, NULL, NULL, napi_default, NULL },
    { "statusH", NULL, statusH, NULL, NULL, NULL, napi_default, NULL },
    { "setEventCallback", NULL, setEventCallback, NULL, NULL, NULL, napi_default, NULL },
    { "prepare",   NULL, napi_prepare,  NULL, NULL, NULL, napi_default, NULL },
    { "play",      NULL, napi_play,     NULL, NULL, NULL, napi_default, NULL },
    { "pause",     NULL, napi_pause,    NULL, NULL, NULL, napi_default, NULL },
    { "resume",    NULL, napi_resume,   NULL, NULL, NULL, napi_default, NULL },
    { "ffmpegCommand", NULL, ffmpegCommand, NULL, NULL, NULL, napi_default, NULL },
    { "screenshot",   NULL, screenshot,   NULL, NULL, NULL, napi_default, NULL },
    { "setForceFallback", NULL, setForceFallback, NULL, NULL, NULL, napi_default, NULL },
    { "setVideoThreadLimitForTest", NULL, setVideoThreadLimitForTest, NULL, NULL, NULL, napi_default, NULL },
    { "audioVolumeForTest", NULL, audioVolumeForTest, NULL, NULL, NULL, napi_default, NULL },
    { "isDegraded", NULL, isDegraded, NULL, NULL, NULL, napi_default, NULL },
    { "isHwDecodeActive", NULL, isHwDecodeActive, NULL, NULL, NULL, napi_default, NULL },
    { "isHwDecodeAvailable", NULL, isHwDecodeAvailable, NULL, NULL, NULL, napi_default, NULL },
    { "hwDecodeStatus", NULL, hwDecodeStatus, NULL, NULL, NULL, napi_default, NULL },
    { "setHwDecodeH", NULL, setHwDecodeH, NULL, NULL, NULL, napi_default, NULL },
    { "setRenderFlip", NULL, setRenderFlip, NULL, NULL, NULL, napi_default, NULL },
    { "subtitleEvents", NULL, subtitleEvents, NULL, NULL, NULL, napi_default, NULL },
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}

/* node_api.h provides NAPI_MODULE itself (no napi_macros.h in this SDK — checked, there
 * is none anywhere in it), and it expands to exactly the explicit constructor +
 * napi_module_register the OHOS docs show.  The modname here must match the .so name
 * that ArkTS imports: libcyffmpeg.so -> "cyffmpeg". */
NAPI_MODULE(cyffmpeg, Init)
