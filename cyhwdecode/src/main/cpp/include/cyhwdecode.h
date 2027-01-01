/*
 * cyhwdecode — hardware video decoding for CYPlayer, packaged separately from the FFmpeg
 * engine.
 *
 * This header is the ONLY shared surface between libcyhwdecode.so (this package) and the
 * FFmpeg engine (libcyffmpeg.so, which dlopens this library and resolves the CYHW_API
 * entries with dlsym).  It deliberately uses plain C types only: no libav* headers, no
 * structs from the engine.  The hardware decoder knows packets in, pixel frames out.
 *
 * Decoder model: the platform OH_AVCodec video decoder in SYNCHRONOUS BUFFER MODE (no
 * callbacks registered).  The caller drives everything from its own thread:
 *   create -> start -> feed() ... get_frame()/release_frame() ... -> destroy
 * All calls are made from the owning thread.  feed() blocks briefly when the decoder has no
 * input buffer free; get_frame() polls or blocks until a decoded frame is available.  A
 * frame's pixel pointers stay valid until release_frame() returns that buffer to the
 * decoder, so the caller copies (or renders) before releasing.
 *
 * Error reporting: functions that can fail take (err, errlen) and write a short
 * human-readable reason there.  Return codes are CYHW_* below.
 */
#ifndef CYHWDECODE_H
#define CYHWDECODE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Exported from libcyhwdecode.so even though the library is compiled with
 * -fvisibility=hidden. */
#define CYHW_API __attribute__((visibility("default")))

/* Return codes (cyhw_feed / cyhw_flush / cyhw_start): 0 = success, negative = failure.
 * cyhw_get_frame has its own return values carved out here. */
#define CYHW_OK 0
#define CYHW_EOS 2              /* cyhw_get_frame: end-of-stream drained */
#define CYHW_ERR (-1)           /* failure; err has the reason */
#define CYHW_ERR_UNSUPPORTED (-2)

/* Codec ids — stable numbers, deliberately not FFmpeg's AVCodecID values. */
#define CYHW_CODEC_AVC 0
#define CYHW_CODEC_HEVC 1
#define CYHW_CODEC_AV1 2
#define CYHW_CODEC_VP9 3
#define CYHW_CODEC_COUNT 4

/* Output pixel layouts. */
#define CYHW_PIXEL_YUV420P 1    /* three planes: Y, U, V */
#define CYHW_PIXEL_NV12 2       /* two planes: Y, then interleaved U/V (U first) */
#define CYHW_PIXEL_NV21 3       /* two planes: Y, then interleaved V/U */
/* Unknown/unsupported layout as reported by the platform (kept so the engine can fall back). */
#define CYHW_PIXEL_OTHER 99

/* pts_us sentinel: the packet/frame carries no timestamp. */
#define CYHW_PTS_NONE INT64_MIN

typedef struct cyhw_decoder cyhw_decoder;

typedef struct cyhw_config {
  int codec;                  /* CYHW_CODEC_* */
  int width, height;          /* stream dimensions (configure hint) */
  int fps;                    /* optional frame rate hint, 0 = unknown */
  const uint8_t *extradata;   /* container codec config (hvcC/avcC/...), may be NULL */
  int extradata_size;
  int pixel_format;           /* 0 = decoder default; or CYHW_PIXEL_* request */
  int max_input_size;         /* bytes per input buffer; 0 = decoder default */
} cyhw_config;

/* One decoded frame.  Plane pointers point into the decoder's output buffer and are valid
 * only until cyhw_release_frame(). */
typedef struct cyhw_frame {
  int64_t pts_us;
  int width, height;          /* visible dimensions */
  int pix_fmt;                /* CYHW_PIXEL_* */
  int stride;                 /* Y row stride in bytes */
  int slice_height;           /* rows allocated per plane (>= height) */
  int chroma_stride;          /* chroma row stride in bytes */
  int chroma_height;          /* rows in the chroma plane */
  const uint8_t *planes[3];
  int key;                    /* 1 = sync/key frame */
  int eos;                    /* 1 = end-of-stream marker (no pixel data) */
  void *priv;                 /* decoder private (buffer index); do not touch */
} cyhw_frame;

/* Library identity — one line, for diagnostics. */
CYHW_API const char *cyhw_version(void);

/* The hardware capability ladder for one codec: bring a decoder up through
 * create / configure / prepare / start and report each step's result (AV_ERR_OK = 0;
 * step 0 holds 0 or -1 because CreateByMime answers NULL, not an error code).  Fills
 * steps_out[5] when non-NULL and returns the first failing index, or -1 if every step
 * passed.  The probe registers no callback (synchronous mode) and feeds no data. */
CYHW_API int cyhw_probe(int codec, int *steps_out, int *failed_at);

/* Device hardware-decode capability: 1 when this device's media framework exposes a HARDWARE
 * video decoder for AVC or HEVC (OH_AVCodec_GetCapabilityByCategory(..., HARDWARE) non-NULL),
 * 0 otherwise.  Unlike cyhw_probe (which only proves *a* decoder can be brought up, possibly
 * software), this answers whether real hardware decode exists — an emulator / software-only
 * device returns 0, so the player's decode button greys out even with this package bundled. */
CYHW_API int cyhw_hw_supported(void);

/* Create a decoder for cfg.  NULL on failure (err says why).  Does not start it yet. */
CYHW_API cyhw_decoder *cyhw_create(const cyhw_config *cfg, char *err, size_t errlen);

/* Configure + prepare + start.  0 on success, CYHW_ERR on failure. */
CYHW_API int cyhw_start(cyhw_decoder *d, char *err, size_t errlen);

/* Queue one compressed packet.  Copies data into a decoder input buffer.  eos=1 queues the
 * end-of-stream marker (data/size ignored).  Returns CYHW_OK or CYHW_ERR. */
CYHW_API int cyhw_feed(cyhw_decoder *d, const uint8_t *data, int size, int64_t pts_us, int key,
                       int eos, char *err, size_t errlen);

/* Poll (timeout_ms = 0) or wait (timeout_ms > 0) for the next decoded frame.
 *   1        = a frame was filled (call release_frame when done)
 *   0        = no frame yet (timeout / stream-changed notification; query again)
 *   CYHW_EOS = end of stream drained
 *   CYHW_ERR = failure (err says why)
 * CYHW_EOS is 2, kept distinct from the 1/0 above. */
CYHW_API int cyhw_get_frame(cyhw_decoder *d, cyhw_frame *out, int timeout_ms, char *err,
                            size_t errlen);

/* Return a frame's output buffer to the decoder. */
CYHW_API void cyhw_release_frame(cyhw_decoder *d, cyhw_frame *f);

/* Abort any in-progress cyhw_feed() wait from another thread (e.g. the consumer hit its cap
 * or the player is stopping) and make further feeds fail fast; cyhw_flush or cyhw_destroy
 * clears the flag.  Never blocks. */
CYHW_API void cyhw_interrupt(cyhw_decoder *d);

/* Discard buffered input/output after a seek.  The decoder stays started. */
CYHW_API int cyhw_flush(cyhw_decoder *d, char *err, size_t errlen);

/* Stop and release everything.  NULL is a no-op. */
CYHW_API void cyhw_destroy(cyhw_decoder *d);

#ifdef __cplusplus
}
#endif
#endif /* CYHWDECODE_H */