/*
 * cyhw_napi.c — ArkTS surface of libcyhwdecode.so: version + hardware capability probe.
 *
 * The playback path itself is driven by libcyffmpeg.so through dlsym on the C API in
 * cyhwdecode.h; this NAPI surface exists so the package can be imported from ArkTS and so
 * diagnostics/tests can ask the device directly what its media framework supports.
 */
#include "cyhwdecode.h"

#include <stdio.h>
#include <string.h>

#include <napi/native_api.h>
#include <node_api.h>

static napi_value version_fn(napi_env env, napi_callback_info info) {
  napi_value out;
  (void)info;
  napi_create_string_utf8(env, cyhw_version(), NAPI_AUTO_LENGTH, &out);
  return out;
}

static const char *const STEPS[5] = { "create", "setcallback", "configure", "prepare", "start" };
static const char *const MIMES[CYHW_CODEC_COUNT] = {
  "video/avc", "video/hevc", "video/av1", "video/vp9"
};

static napi_value probe_one(napi_env env, int codec) {
  int steps[5] = { 0, 0, 0, 0, 0 };
  int failed = -1, i;
  napi_value obj, arr, item, mime, fi;

  cyhw_probe(codec, steps, &failed);
  napi_create_object(env, &obj);
  napi_create_string_utf8(env, MIMES[codec], NAPI_AUTO_LENGTH, &mime);
  napi_set_named_property(env, obj, "mime", mime);
  napi_create_int32(env, failed, &fi);
  napi_set_named_property(env, obj, "failed_at", fi);

  napi_create_array_with_length(env, 5, &arr);
  for (i = 0; i < 5; i++) {
    napi_value stepname, result;
    napi_create_object(env, &item);
    napi_create_string_utf8(env, STEPS[i], NAPI_AUTO_LENGTH, &stepname);
    napi_create_int32(env, steps[i], &result);
    napi_set_named_property(env, item, "step", stepname);
    napi_set_named_property(env, item, "result", result);
    napi_set_element(env, arr, (uint32_t)i, item);
  }
  napi_set_named_property(env, obj, "steps", arr);
  return obj;
}

static napi_value hwProbe_fn(napi_env env, napi_callback_info info) {
  static const char *const KEYS[CYHW_CODEC_COUNT] = { "avc", "hevc", "av1", "vp9" };
  napi_value out;
  int c;
  (void)info;
  napi_create_object(env, &out);
  for (c = 0; c < CYHW_CODEC_COUNT; c++) {
    napi_value obj = probe_one(env, c);
    napi_set_named_property(env, out, KEYS[c], obj);
  }
  return out;
}

static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
    { "version", NULL, version_fn, NULL, NULL, NULL, napi_default, NULL },
    { "hwProbe", NULL, hwProbe_fn, NULL, NULL, NULL, napi_default, NULL },
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}

NAPI_MODULE(cyhwdecode, Init)