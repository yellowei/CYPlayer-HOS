/*
 * cyhw_probe.c — the hardware capability ladder, moved here with the rest of the
 * OH_AVCodec code (it used to live in the FFmpeg engine as hwprobe.c).
 *
 * The question the ladder answers: can THIS device's media framework bring up a video
 * decoder for this codec?  It registers a no-op asynchronous callback (legacy
 * OH_AVCodecAsyncCallback, whose signatures the headers pin to OH_AVMemory) only because
 * Prepare/Start in asynchronous mode expect one; no data moves.  The playback decoder in
 * cyhw_codec.c uses synchronous mode instead.
 */
#include "cyhwdecode.h"

#include <stdio.h>
#include <string.h>

#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_averrors.h>
#include <multimedia/player_framework/native_avformat.h>

#define HWPROBE_STEPS 5

static void on_error(OH_AVCodec *codec, int32_t errorCode, void *userData) {
  (void)codec; (void)errorCode; (void)userData;
}
static void on_stream_changed(OH_AVCodec *codec, OH_AVFormat *format, void *userData) {
  (void)codec; (void)format; (void)userData;
}
static void on_need_input(OH_AVCodec *codec, uint32_t index, OH_AVMemory *data, void *userData) {
  (void)codec; (void)index; (void)data; (void)userData;
}
static void on_new_output(OH_AVCodec *codec, uint32_t index, OH_AVMemory *data, void *userData) {
  (void)codec; (void)index; (void)data; (void)userData;
}

static const char *probe_mime(int codec) {
  switch (codec) {
    case CYHW_CODEC_HEVC: return OH_AVCODEC_MIMETYPE_VIDEO_HEVC;
    case CYHW_CODEC_AV1:  return OH_AVCODEC_MIMETYPE_VIDEO_AV1;
    case CYHW_CODEC_VP9:  return OH_AVCODEC_MIMETYPE_VIDEO_VP9;
    case CYHW_CODEC_AVC:
    default:              return OH_AVCODEC_MIMETYPE_VIDEO_AVC;
  }
}

int cyhw_probe(int codec, int *steps_out, int *failed_at) {
  OH_AVCodecAsyncCallback cb = { on_error, on_stream_changed, on_need_input, on_new_output };
  OH_AVCodec *dec;
  OH_AVFormat *fmt;
  int step[HWPROBE_STEPS];
  int i, fail = -1;

  for (i = 0; i < HWPROBE_STEPS; i++)
    step[i] = -1;

  dec = OH_VideoDecoder_CreateByMime(probe_mime(codec));
  if (!dec) {
    step[0] = -1;
    if (steps_out)
      for (i = 0; i < HWPROBE_STEPS; i++) steps_out[i] = step[i];
    if (failed_at) *failed_at = 0;
    return 0;
  }
  step[0] = 0;

  fmt = OH_AVFormat_Create();
  if (!fmt) {
    step[1] = -1;
    OH_VideoDecoder_Destroy(dec);
    if (steps_out)
      for (i = 0; i < HWPROBE_STEPS; i++) steps_out[i] = step[i];
    if (failed_at) *failed_at = 1;
    return 1;
  }
  /* The golden's size — a hint, the ladder is the point. */
  OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_WIDTH, 320);
  OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_HEIGHT, 240);

  step[1] = (int)OH_VideoDecoder_SetCallback(dec, cb, NULL);
  step[2] = (int)OH_VideoDecoder_Configure(dec, fmt);
  step[3] = (int)OH_VideoDecoder_Prepare(dec);
  step[4] = (int)OH_VideoDecoder_Start(dec);

  for (i = 0; i < HWPROBE_STEPS; i++) {
    if (step[i] != 0) {
      fail = i;
      break;
    }
  }
  if (step[4] == 0)
    OH_VideoDecoder_Stop(dec);
  OH_VideoDecoder_Destroy(dec);
  OH_AVFormat_Destroy(fmt);

  if (steps_out)
    for (i = 0; i < HWPROBE_STEPS; i++) steps_out[i] = step[i];
  if (failed_at) *failed_at = fail;
  return fail;   /* -1 = ladder passed; otherwise the index of the first failing step */
}

/* Device hardware-decode capability (see cyhwdecode.h).  Queries the media framework for a
 * HARDWARE-category decoder capability for the two codecs the hardware main path serves
 * (H.264 / H.265).  A software-only device (emulator) has no HARDWARE component and answers 0.
 * Cached after the first call — the capability set does not change at runtime. */
int cyhw_hw_supported(void) {
  static int cached = -1;
  if (cached >= 0)
    return cached;
  const OH_AVCapability *avc =
      OH_AVCodec_GetCapabilityByCategory(OH_AVCODEC_MIMETYPE_VIDEO_AVC, false, HARDWARE);
  const OH_AVCapability *hevc =
      OH_AVCodec_GetCapabilityByCategory(OH_AVCODEC_MIMETYPE_VIDEO_HEVC, false, HARDWARE);
  cached = (avc != NULL || hevc != NULL) ? 1 : 0;
  return cached;
}