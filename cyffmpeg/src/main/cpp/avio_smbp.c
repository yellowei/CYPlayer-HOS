/*
 * The AVIO bridge over libsmb2 — see avio_smbp.h for why this exists.
 *
 * Every libsmb2 call here is the SYNC variant, because AVIO's read/seek callbacks are
 * synchronous.  That is the whole reason D3's main path is viable without an event loop;
 * the async variants exist and would need one.
 *
 * Signatures below were read off the installed headers, not recalled — libsmb2's public
 * header is not self-contained and its names are easy to guess wrong (there is no
 * smb2_set_user_name; the real one is smb2_set_user).
 */
#include "avio_smbp.h"

#include <stdio.h>      /* snprintf, SEEK_SET/CUR/END */
#include <string.h>
#include <errno.h>
#include <fcntl.h>      /* O_RDONLY, the flag libsmb2's own examples pass */

#include <libavutil/mem.h>
#include <libavutil/error.h>

/* Order matters — see the header. */
#include <smb2/smb2.h>
#include <smb2/libsmb2.h>

/* 64 KiB, not the 4 KiB the header suggests as a default: every read here is a network
 * round trip, and the buffer size is what amortises it. */
#define BRIDGE_BUF (64 * 1024)

struct smb_bridge {
  struct smb2_context *ctx;
  struct smb2fh *fh;
  int64_t size;
};

static int smb_read(void *opaque, uint8_t *buf, int buf_size) {
  struct smb_bridge *b = opaque;
  int n;

  if (buf_size <= 0)
    return AVERROR(EINVAL);

  n = smb2_read(b->ctx, b->fh, buf, (uint32_t)buf_size);
  if (n < 0)
    return AVERROR(EIO);
  /* libsmb2 reports end-of-file as 0.  avio_alloc_context's own doc says a stream
   * protocol's read callback "must never return 0 but rather a proper AVERROR code" —
   * returning 0 here would spin.  This is the conversion D3 means by "语义要做对". */
  if (n == 0)
    return AVERROR_EOF;
  return n;
}

static int64_t smb_seek(void *opaque, int64_t offset, int whence) {
  struct smb_bridge *b = opaque;
  uint64_t pos = 0;   /* the out-param is uint64_t*; widened back to int64_t on return */

  /* AVIO asks for the size through the whence slot, not through a separate callback. */
  if (whence == AVSEEK_SIZE)
    return b->size;
  if (whence != SEEK_SET && whence != SEEK_CUR && whence != SEEK_END)
    return -1;

  /* smb2_lseek hands back the resulting position, which is exactly what AVIO wants
   * returned — so there is no position of our own to keep in sync. */
  if (smb2_lseek(b->ctx, b->fh, offset, whence, &pos) < 0)
    return -1;
  return (int64_t)pos;
}

#define FAIL(b, reason) do { snprintf(err, errlen, "%s", (reason)); goto fail; } while (0)

AVIOContext *avio_smbp_open(const struct smb_target *t, char *err, size_t errlen) {
  /* NULL-initialised, not cosmetic: the FAIL() macro's first argument is the REASON, not
   * the pointer, so the early validation bails reach `goto fail` before b is ever
   * assigned — and the cleanup path there reads it.  Uninitialised, that is a garbage
   * av_free().  -Wuninitialized caught it. */
  struct smb_bridge *b = NULL;
  struct smb2_stat_64 st;
  uint8_t *buf;
  AVIOContext *avio;

  err[0] = '\0';
  if (!t || !t->server || !t->share || !t->path)
    FAIL(NULL, "target needs server, share and path");

  b = av_mallocz(sizeof *b);
  if (!b)
    FAIL(NULL, "out of memory");

  b->ctx = smb2_init_context();
  if (!b->ctx)
    FAIL(b, "smb2_init_context");

  if (t->user)     smb2_set_user(b->ctx, t->user);
  if (t->password) smb2_set_password(b->ctx, t->password);
  if (t->domain)   smb2_set_domain(b->ctx, t->domain);
  if (t->timeout_s > 0) smb2_set_timeout(b->ctx, t->timeout_s);

  /* The 4th argument is a per-connection user override; NULL means "use what the context
   * already carries", which is what the credential setters above are for. */
  if (smb2_connect_share(b->ctx, t->server, t->share, NULL) != 0) {
    /* Report WHY, not just THAT.  A bare "failed" cannot tell an auth rejection from a
     * socket that never connected, and on the demo page those look identical.  The string
     * is libsmb2's own; the nerror is the server's NT status — 0xc000006d logon failure,
     * 0xc0000072 account disabled, 0xc0000022 access denied — and 0 there means we never
     * got a reply at all, which is the network case. */
    snprintf(err, errlen, "smb2_connect_share failed: %s (nterror 0x%08x, errno %d)",
             smb2_get_error(b->ctx), (unsigned)smb2_get_nterror(b->ctx), errno);
    goto fail;
  }

  b->fh = smb2_open(b->ctx, t->path, O_RDONLY);
  if (!b->fh)
    FAIL(b, "smb2_open failed (path, or it is a directory)");

  if (smb2_fstat(b->ctx, b->fh, &st) != 0)
    FAIL(b, "smb2_fstat failed");
  b->size = (int64_t)st.smb2_size;

  /* The buffer must come from av_malloc: libavformat may free and replace it at any
   * point, and it is the caller's to free afterwards (see avio_smbp_close). */
  buf = av_malloc(BRIDGE_BUF);
  if (!buf)
    FAIL(b, "out of memory for the avio buffer");

  avio = avio_alloc_context(buf, BRIDGE_BUF, 0, b, smb_read, NULL, smb_seek);
  if (!avio) {
    av_free(buf);
    FAIL(b, "avio_alloc_context");
  }
  return avio;

fail:
  if (b) {
    if (b->fh)  smb2_close(b->ctx, b->fh);
    if (b->ctx) smb2_destroy_context(b->ctx);
    av_free(b);
  }
  return NULL;
}

void avio_smbp_close(AVIOContext *avio) {
  struct smb_bridge *b;

  if (!avio)
    return;
  b = avio->opaque;

  if (b) {
    if (b->fh)
      smb2_close(b->ctx, b->fh);
    if (b->ctx) {
      /* Teardown on an already-dead socket returns an error.  That is expected on a
       * dropped connection and must not be reported as a leak. */
      smb2_disconnect_share(b->ctx);
      smb2_destroy_context(b->ctx);
    }
    av_free(b);
  }

  /* Free the buffer AVIOContext points at NOW — not the one we handed in, which
   * libavformat may already have replaced.  avio_context_free does not do this for us;
   * the header assigns that job to the caller. */
  av_free(avio->buffer);
  avio_context_free(&avio);
}
