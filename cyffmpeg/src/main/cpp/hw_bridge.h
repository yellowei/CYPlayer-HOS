/*
 * hw_bridge.h — the FFmpeg engine's thin client of the separate hardware decode package.
 *
 * The OH_AVCodec backend lives in @cy/harmonyos-hwdecode (libcyhwdecode.so) and is NOT part
 * of the FFmpeg engine's build or HAR.  This bridge is the only place the engine knows the
 * package exists: it dlopens the library at runtime and resolves cyhwdecode.h's C API.  If
 * the package is not installed the bridge answers NULL and every hardware ask falls back to
 * software — the engine stays fully functional without it.
 */
#ifndef CYPLAYER_HW_BRIDGE_H
#define CYPLAYER_HW_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#include "cyhwdecode.h"

struct cyhw_api {
  const char *(*version)(void);
  int (*probe)(int codec, int *steps_out, int *failed_at);
  int (*hw_supported)(void);
  cyhw_decoder *(*create)(const cyhw_config *cfg, char *err, size_t errlen);
  int (*start)(cyhw_decoder *d, char *err, size_t errlen);
  int (*feed)(cyhw_decoder *d, const uint8_t *data, int size, int64_t pts_us, int key, int eos,
              char *err, size_t errlen);
  int (*get_frame)(cyhw_decoder *d, cyhw_frame *out, int timeout_ms, char *err, size_t errlen);
  void (*release_frame)(cyhw_decoder *d, cyhw_frame *f);
  void (*interrupt)(cyhw_decoder *d);
  int (*flush)(cyhw_decoder *d, char *err, size_t errlen);
  void (*destroy)(cyhw_decoder *d);
};

/* Load libcyhwdecode.so once (thread-safe) and return its resolved table, or NULL when the
 * package is absent or incomplete.  Logs the outcome once through hilog. */
const struct cyhw_api *hw_api(void);

#endif /* CYPLAYER_HW_BRIDGE_H */