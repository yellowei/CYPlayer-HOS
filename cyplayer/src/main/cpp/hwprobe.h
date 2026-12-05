/*
 * Task 2.3's spike, stated as the question it answers: can THIS device's media framework
 * actually bring up an OH_AVCodec video decoder?  The emulator is the test target so far, and
 * the OH_AVCodec NDK talks to the media framework's codec service over IPC — if that service
 * does not run video codecs here, the hardware path can only be verified on a real device and
 * the emulator tests the fallback.  The repo's rule for the most expensive uncertainty (task
 * 1.1's whole point): probe it before building on it.
 *
 * The ladder below is the backend's init path verbatim — create, setcallback, configure,
 * prepare, start — because the framework answers the question at exactly these calls, before
 * any buffer moves.  When the answer is "yes," this file grows a data path and becomes the
 * backend; when it is "no," the same ladder is the fallback trigger.
 *
 * The callbacks are registered because SetCallback is required before Prepare, and they never
 * fire — the probe feeds no data.  Every API used here was verified against the installed SDK
 * headers (2026-10-23), not recalled: OH_AVFormat_Create (not _New), the OH_AVCODEC_MIMETYPE_*
 * externs, the OH_MD_KEY_* externs, and AV_ERR_OK in native_averrors.h.
 */
#ifndef CYPLAYER_HWPROBE_H
#define CYPLAYER_HWPROBE_H

#include <stddef.h>

/* The ladder, in order.  Each slot holds the call's OH_AVErrCode (AV_ERR_OK = 0); create's
 * holds 0 or -1, because CreateByMime answers NULL, not an error code — and NULL at create is
 * the framework's whole answer, so the ladder stops there. */
#define HWPROBE_STEPS 5
#define HWPROBE_CODECS 4
struct hwprobe_result {
  char mime[16];                    /* what the framework's own constant said */
  int step[HWPROBE_STEPS];          /* create, setcallback, configure, prepare, start */
  int failed_at;                    /* first non-zero slot, or -1 if the ladder passed */
};

/* codec: 0 = AVC (h264), 1 = HEVC (h265), 2 = AV1, 3 = VP9.  AVC/HEVC were D6's; the last two
 * were task 7.1's question (an answer of "no decoder" is failed_at 0 at create).  Runs the
 * ladder, fills `out`, cleans up after itself (stop only if start succeeded, then destroy, then
 * destroy the format).  One call per codec, no shared state — the test runs all four. */
void hwprobe_run(struct hwprobe_result *out, int codec);

#endif /* CYPLAYER_HWPROBE_H */
