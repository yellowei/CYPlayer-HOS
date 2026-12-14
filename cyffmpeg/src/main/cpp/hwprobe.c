/*
 * Task 2.3's spike — see hwprobe.h for the question and for why the ladder is the answer.
 *
 * This is the only place in the native layer that touches the OH_AVCodec NDK so far, and it
 * deliberately does the minimum the question needs: bring a decoder up and take it down
 * without moving a byte.  The media framework answers at create/configure/prepare/start; if
 * it answers, the backend that gets built here will add the buffer dance around this same
 * ladder.
 */
#include "hwprobe.h"

#include <stdio.h>
#include <string.h>

#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_averrors.h>

/* Registered because SetCallback is required before Prepare; none of these ever fire — the
 * probe feeds no data.  Signatures are the headers' (verified 2026-10-23): the struct
 * SetCallback takes is OH_AVCodecAsyncCallback (the OH_AVCodecCallback struct is the newer
 * one, and SetCallback's own signature still names the Async one). */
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

/* codec index -> the framework's own mime constant.  Two names were D6's (AVC/HEVC); 7.1 added
 * AV1 and VP9 because the same question ("does THIS device bring a decoder up?") decides whether
 * those two encodings can ever leave software.  The strings are the SDK's, not ours. */
static const char *mime_of(int codec) {
  switch (codec) {
    case 1: return OH_AVCODEC_MIMETYPE_VIDEO_HEVC;
    case 2: return OH_AVCODEC_MIMETYPE_VIDEO_AV1;
    case 3: return OH_AVCODEC_MIMETYPE_VIDEO_VP9;
    default: return OH_AVCODEC_MIMETYPE_VIDEO_AVC;
  }
}

void hwprobe_run(struct hwprobe_result *out, int codec) {
  OH_AVCodecAsyncCallback cb = { on_error, on_stream_changed, on_need_input, on_new_output };
  OH_AVCodec *dec;
  OH_AVFormat *fmt;
  const char *mime;
  int i;

  memset(out, 0, sizeof *out);
  out->failed_at = -1;

  mime = mime_of(codec);
  snprintf(out->mime, sizeof out->mime, "%s", mime);

  out->step[0] = -1;
  dec = OH_VideoDecoder_CreateByMime(mime);
  if (!dec) {
    out->failed_at = 0;
    return;                       /* the framework's "no," and the whole answer */
  }
  out->step[0] = 0;

  fmt = OH_AVFormat_Create();
  if (!fmt) {
    out->failed_at = 1;
    OH_VideoDecoder_Destroy(dec);
    return;
  }
  /* The golden's size.  A hint — the framework may ignore it at this stage; the probe is the
   * ladder, not the values. */
  OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_WIDTH, 320);
  OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_HEIGHT, 240);

  out->step[1] = (int)OH_VideoDecoder_SetCallback(dec, cb, NULL);
  out->step[2] = (int)OH_VideoDecoder_Configure(dec, fmt);
  out->step[3] = (int)OH_VideoDecoder_Prepare(dec);
  out->step[4] = (int)OH_VideoDecoder_Start(dec);

  for (i = 0; i < HWPROBE_STEPS; i++) {
    if (out->step[i] != 0) {
      out->failed_at = i;
      break;
    }
  }

  /* Stop only if start succeeded — a decoder that never started is not running.  Destroy
   * always; the format always. */
  if (out->step[4] == 0)
    OH_VideoDecoder_Stop(dec);
  OH_VideoDecoder_Destroy(dec);
  OH_AVFormat_Destroy(fmt);
}
