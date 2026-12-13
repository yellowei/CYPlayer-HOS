/*
 * Task 2.1's demux layer — see demux.h for what it is for.
 *
 * One routing rule, and it is the whole point of D3: smbp:// goes through the bridge,
 * everything else goes straight to avformat.  Above this file a source is a source; the
 * difference stops here.  It lives in demux_open now, and only there — 2.2's decode layer
 * opens its sources through that function rather than getting a second copy of the rule to
 * drift out of sync with the first.
 *
 * Two ownership facts read off the source rather than recalled, because both are the kind
 * that silently double-free:
 *   - avformat_open_input's documented custom-IO path is "preallocate the format context
 *     and set its pb field", and a user-supplied context is freed on failure — so the
 *     failure paths here must not free it again.
 *   - avformat_close_input calls avio_close() on s->pb UNLESS AVFMT_FLAG_CUSTOM_IO is set
 *     (libavformat/demux.c:384).  We supplied the pb, so the flag is not optional; without
 *     it the bridge's AVIOContext gets closed by avformat and again by us.
 */
#include "demux.h"
#include "avio_smbp.h"

#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <stdarg.h>
#include <pthread.h>

#include <hilog/log.h>

#include <libavformat/avformat.h>
#include <libavformat/avio.h>

#include <libavcodec/codec_par.h>
#include <libavcodec/codec_desc.h> /* AVCodecDescriptor, avcodec_descriptor_get */
#include <libavcodec/codec_id.h>   /* avcodec_profile_name */
#include <libavcodec/defs.h>       /* AV_PROFILE_UNKNOWN — it lives here, not in codec_id.h */

#include <libavutil/avutil.h>      /* av_get_media_type_string, AV_NOPTS_VALUE, AV_TIME_BASE */
#include <libavutil/channel_layout.h>
#include <libavutil/dict.h>
#include <libavutil/error.h>
#include <libavutil/log.h>         /* av_log_set_callback — the bridge below */
#include <libavutil/mathematics.h> /* av_rescale_q */
#include <libavutil/pixdesc.h>
#include <libavutil/rational.h>
#include <libavutil/time.h>        /* av_gettime_relative — the open deadline's clock */

#include <libssh/libssh.h>         /* ssh_init — the DRBG seed the libssh protocol needs */

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

#define SMBP_PREFIX "smbp://"

/* Task 5.2: libavformat's own diagnosis — libssh's ssh_get_error text, the socket errno
 * strings — only ever went to stderr, and an app process has no stderr anyone can read.
 * That is why a failed sftp:// open used to be a bare "-5".  WARNING and worse now also go
 * to hilog; everything is still handed to the default callback, so the CLI's own output
 * (ffmpegCommand) behaves exactly as before.
 *
 * Repeats are collapsed: the hls demuxer answers one bad segment with a "header damaged"
 * per packet, and 300 identical lines a second bury the line that matters.  Same text
 * within a second is counted, and the count is reported when the text changes. */
static pthread_mutex_t g_avlog_lock = PTHREAD_MUTEX_INITIALIZER;
static char g_avlog_last[256];
static char g_avlog_prev[256];
static int g_avlog_repeat;
static int64_t g_avlog_last_us;

static void cyp_av_log(void *avcl, int level, const char *fmt, va_list vl) {
  if (level <= AV_LOG_WARNING) {
    char line[1024];
    va_list copy;
    va_copy(copy, vl);
    vsnprintf(line, sizeof line, fmt, copy);
    va_end(copy);
    for (char *p = line; *p; p++)
      if (*p == '\n' || *p == '\r')
        *p = ' ';

    const int64_t now = av_gettime_relative();
    int repeats = 0;

    pthread_mutex_lock(&g_avlog_lock);
    if (line[0] && strcmp(line, g_avlog_last) == 0 && now - g_avlog_last_us < 1000000) {
      g_avlog_repeat++;
      g_avlog_last_us = now;
      pthread_mutex_unlock(&g_avlog_lock);
      av_log_default_callback(avcl, level, fmt, vl);
      return;
    }
    if (g_avlog_repeat > 0) {
      repeats = g_avlog_repeat;
      memcpy(g_avlog_prev, g_avlog_last, sizeof g_avlog_prev);
    }
    snprintf(g_avlog_last, sizeof g_avlog_last, "%s", line);
    g_avlog_repeat = 0;
    g_avlog_last_us = now;
    pthread_mutex_unlock(&g_avlog_lock);

    if (repeats > 0)
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "av: (previous line repeated %{public}d more times) %{public}s",
                   repeats, g_avlog_prev);
    OH_LOG_Print(LOG_APP, level <= AV_LOG_ERROR ? LOG_ERROR : LOG_WARN,
                 LOG_DOMAIN, LOG_TAG, "av: %{public}s", line);
  }
  av_log_default_callback(avcl, level, fmt, vl);
}

static void cyp_av_log_install(void) {
  av_log_set_callback(cyp_av_log);
}

static void cyp_ensure_av_log(void) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;

  pthread_once(&once, cyp_av_log_install);
}

/* Task 5.2: FFmpeg's libssh.c never calls ssh_init(), and libssh's mbedTLS backend keeps its
 * CTR_DRBG in a static that only ssh_init() seeds.  An unseeded DRBG has a NULL entropy
 * callback, so the FIRST ssh_get_random — sent from callback_receive_banner, i.e. one packet
 * into the handshake — jumps to address 0 (measured on the emulator 2026-12-13: SIGSEGV
 * SEGV_MAPERR at 0, frame mbedtls_ctr_drbg_reseed_internal).  One init, process lifetime;
 * ssh_finalize is deliberately not called — the DRBG stays valid for every later session. */
static void cyp_libssh_install(void) {
  unsigned char probe[8] = {0};
  int rc = ssh_init();

  /* ssh_get_random is the exact call that jumped to NULL before the mbedTLS threading
   * define landed, so the init also proves the DRBG answers — a failed init is reported
   * here instead of as a crash two frames into a handshake. */
  int rr = ssh_get_random(probe, sizeof probe, 0);

  if (rc != SSH_OK || rr != 1)
    OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                 "libssh init rc=%{public}d random rc=%{public}d — sftp:// will fail",
                 rc, rr);
}

static void cyp_ensure_libssh(void) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;

  pthread_once(&once, cyp_libssh_install);
}

/* Task 6.3: a network open has to answer inside the platform's main-thread watchdog.
 * Measured 2026-12-05 (fixture/har-consumer): a host whose name resolves to a blackholed
 * address held prepare() 5.6 s, and the system killed the process with THREAD_BLOCK_6S.
 * The socket option bounds the connect; this deadline bounds open + find_stream_info
 * together — DNS resolution included, which the option never covered. */
#define CYP_NET_OPEN_TIMEOUT_US (2000 * 1000)

/* The deadline test, handed to libavformat as AVFormatContext.interrupt_callback.  It is
 * called from wherever libavformat blocks, so it must stay branch-free and allocation-free;
 * the opaque pointer is the demux_source itself (its lifetime outlives the open). */
static int open_interrupt(void *opaque) {
  struct demux_source *s = (struct demux_source *)opaque;

  /* Task 6.3b: the caller's own give-up, checked before the deadline so a cancel answers at
   * once rather than at the deadline. */
  if (s->cancel_flag && *s->cancel_flag) {
    s->open_cancelled = 1;
    return 1;
  }
  if (s->open_deadline_us > 0 && av_gettime_relative() >= s->open_deadline_us) {
    s->open_timed_out = 1;
    return 1;
  }
  return 0;
}

/* file paths and the smbp bridge have their own bounds; everything else that names a
 * protocol gets the deadline. */
static int is_network_url(const char *url) {
  return strstr(url, "://") != NULL;
}

/* Fixed buffers, no allocation on the path under test — the smoke test should be failing
 * for reasons to do with demuxing, not with our bookkeeping. */
struct smbp_parts {
  char server[256], share[256], path[256];
  char user[128], password[128];
};

static void put(char *dst, size_t n, const char *src) {
  if (!dst || n == 0)
    return;
  if (!src) {
    dst[0] = '\0';
    return;
  }
  snprintf(dst, n, "%s", src);
}

#define FAIL(reason) do { snprintf(err, errlen, "%s", (reason)); goto fail; } while (0)

/* Per-stream duration lives in the stream's own time base, so it needs rescaling; and for
 * some containers avformat does not report it at all (matroska among them — measured on the
 * golden files, ffprobe answers N/A there where mp4 answers 2.000000).  "Not reported" is
 * therefore a value of its own, not zero: a baseline that cannot tell those apart cannot
 * catch a regression that turns a reported duration into an unreported one. */
static long long duration_to_us(int64_t d, AVRational tb) {
  const AVRational us = { 1, 1000000 };

  if (d == AV_NOPTS_VALUE || d == 0)
    return DEMUX_NO_DURATION;
  if (tb.num <= 0 || tb.den <= 0)
    return DEMUX_NO_DURATION;
  return (long long)av_rescale_q(d, tb, us);
}

/* smbp://[user[:password]@]server[:port]/share/path
 *
 * `path` comes out share-relative with NO leading slash.  That is measured, not stylistic:
 * libsmb2's smb2_open fails when the path carries one (2026-10-21, the probe went through
 * the moment the slash came off), so the URL form and the bridge argument differ here and
 * the conversion belongs in this function. */
static int parse_smbp(const char *url, struct smbp_parts *pp, char *err, size_t errlen) {
  const char *p = url + strlen(SMBP_PREFIX);
  const char *at = strchr(p, '@');
  const char *slash, *seg2;
  size_t n;

  memset(pp, 0, sizeof *pp);

  if (at) {
    const char *c = strchr(p, ':');
    if (c && c < at) {                                   /* user:password@ */
      n = (size_t)(c - p);
      if (n >= sizeof pp->user) FAIL("smbp: user too long");
      memcpy(pp->user, p, n); pp->user[n] = '\0';
      n = (size_t)(at - c - 1);
      if (n >= sizeof pp->password) FAIL("smbp: password too long");
      memcpy(pp->password, c + 1, n); pp->password[n] = '\0';
    } else {
      n = (size_t)(at - p);
      if (n >= sizeof pp->user) FAIL("smbp: user too long");
      memcpy(pp->user, p, n); pp->user[n] = '\0';
    }
    p = at + 1;
  }

  slash = strchr(p, '/');
  if (!slash || !slash[1])
    FAIL("smbp url needs server and share: smbp://[user[:pass]@]server/share/path");

  n = (size_t)(slash - p);
  if (n >= sizeof pp->server) FAIL("smbp: server too long");
  memcpy(pp->server, p, n); pp->server[n] = '\0';
  /* A :port stays attached — smb_target.server is documented as host[:port], so splitting
   * it here would only add a place to be wrong. */

  seg2 = slash + 1;
  slash = strchr(seg2, '/');
  if (!slash || !slash[1])
    FAIL("smbp url needs a path inside the share");

  n = (size_t)(slash - seg2);
  if (n >= sizeof pp->share) FAIL("smbp: share too long");
  memcpy(pp->share, seg2, n); pp->share[n] = '\0';

  /* No leading slash — see the comment above. */
  put(pp->path, sizeof pp->path, slash + 1);

  return 0;

fail:
  return -1;
}

static void fill_stream(struct demux_stream *ds, const AVStream *st) {
  const AVCodecParameters *par = st->codecpar;
  const AVDictionaryEntry *lang;
  char buf[128];

  ds->index = (int)st->index;
  put(ds->codec_type, sizeof ds->codec_type, av_get_media_type_string(par->codec_type));

  /* The descriptor gives the codec name without opening a decoder, which is the whole
   * idea of a probe — opening a decoder per stream is 2.2's job. */
  if (par->codec_id != AV_CODEC_ID_NONE) {
    const AVCodecDescriptor *desc = avcodec_descriptor_get(par->codec_id);
    put(ds->codec_name, sizeof ds->codec_name, desc ? desc->name : NULL);
  }

  /* avcodec_profile_name takes the id directly, which is what we have; the codec-based
   * av_get_profile_name would need a opened AVCodec, which a probe does not have. */
  if (par->profile != AV_PROFILE_UNKNOWN)
    put(ds->profile, sizeof ds->profile, avcodec_profile_name(par->codec_id, par->profile));

  if (par->codec_type == AVMEDIA_TYPE_VIDEO) {
    ds->width = par->width;
    ds->height = par->height;
    if (par->format != AV_PIX_FMT_NONE)
      put(ds->pix_fmt, sizeof ds->pix_fmt, av_get_pix_fmt_name(par->format));
  }

  if (par->codec_type == AVMEDIA_TYPE_AUDIO) {
    ds->sample_rate = par->sample_rate;
    ds->channels = par->ch_layout.nb_channels;
    if (par->ch_layout.nb_channels > 0 &&
        av_channel_layout_describe(&par->ch_layout, buf, sizeof buf) > 0)
      put(ds->channel_layout, sizeof ds->channel_layout, buf);
  }

  ds->duration_us = duration_to_us(st->duration, st->time_base);
  ds->nb_frames = (long long)st->nb_frames;

  lang = av_dict_get(st->metadata, "language", NULL, 0);
  put(ds->language, sizeof ds->language, lang ? lang->value : NULL);
}

/* One cleanup path, used by every exit.  It has to be one path: avformat_open_input frees a
 * user-supplied context on failure and sets the caller's pointer to NULL, so a hand-written
 * per-branch cleanup either double-frees or leaks, and it is the double-free that shows up
 * three days later.  The bridge is ours on every path — avformat never owned it, which is
 * exactly what AVFMT_FLAG_CUSTOM_IO records.
 *
 * The order is load-bearing too: the format context can still reach through pb while it
 * closes, so the bridge has to outlive it.  Public now because the decode layer opens its
 * sources through demux_open, and whatever opens has to close. */
void demux_close(struct demux_source *src) {
  if (src->fmt)
    avformat_close_input(&src->fmt);   /* sets it to NULL itself */
  if (src->bridge) {
    avio_smbp_close(src->bridge);
    src->bridge = NULL;
  }
}

/* Task 5.3: `scheme://user:secret@host/path` -> `scheme://user:***@host/path`.
 *
 * Everything that logs, displays or returns a URL it did not compose goes through here.  The
 * rewrite only ever shortens, so in-place use is safe.  A URL with no userinfo, no '@' in the
 * authority, or no "://" at all is copied unchanged — a local path cannot carry a password,
 * and inventing a redaction for it would only make the log less true. */
void demux_redact_url(const char *in, char *out, size_t outlen) {
  const char *scheme, *auth, *slash, *at, *colon;
  size_t before, after;

  if (!in || !out || outlen == 0)
    return;
  scheme = strstr(in, "://");
  if (!scheme) {
    put(out, outlen, in);
    return;
  }
  auth = scheme + 3;
  slash = strchr(auth, '/');
  at = NULL;
  for (const char *p = auth; *p && (!slash || p < slash); p++)
    if (*p == '@')
      at = p;
  colon = at ? memchr(auth, ':', (size_t)(at - auth)) : NULL;
  if (!at || !colon) {   /* no userinfo, or user-only — nothing secret to hide */
    put(out, outlen, in);
    return;
  }

  before = (size_t)(colon - in);
  after = (size_t)(at - in);   /* resume at the '@' so the delimiter itself is kept */
  if (before >= outlen)
    before = outlen - 1;
  memcpy(out, in, before);
  out[before] = '\0';
  strncat(out, ":***", outlen - strlen(out) - 1);
  strncat(out, in + after, outlen - strlen(out) - 1);
}

/* Task 5.3: host-key verification, done by US rather than by ffmpeg.
 *
 * Measured 2026-12-13: ffmpeg 7.1's sftp client has no host-key switch at all — the
 * `verifyhost` AVOption in libavformat belongs to the TLS protocol ("Verify against a
 * specific hostname", next to ca_file/tls_verify); libssh's own option list is only
 * timeout/truncate/private_key.  So there is nothing to set on the ffmpeg side, and a
 * "verifyHost" that silently did nothing would be worse than none.
 *
 * What this does instead: one short libssh connect, `ssh_session_is_known_server()`, then
 * hang up — before any credential is offered and before avformat sees the URL.  The verdict
 * is a different sentence from a password failure, which is the whole point (5.2's
 * acceptance line).  The cost is one extra TCP+TLS handshake, paid only when asked for. */
static int parse_host_port(const char *url, char *host, size_t hostlen, int *port, int defport) {
  const char *p = strstr(url, "://");
  const char *auth, *slash, *at = NULL, *colon;

  if (!p)
    return -1;
  auth = p + 3;
  slash = strchr(auth, '/');
  for (const char *q = auth; *q && (!slash || q < slash); q++)
    if (*q == '@')
      at = q;
  if (at)
    auth = at + 1;
  colon = NULL;
  for (const char *q = auth; *q && (!slash || q < slash); q++)
    if (*q == ':')
      colon = q;

  *port = defport;
  if (colon) {
    if ((size_t)(colon - auth) >= hostlen)
      return -1;
    memcpy(host, auth, (size_t)(colon - auth));
    host[colon - auth] = '\0';
    *port = atoi(colon + 1);
  } else {
    size_t n = slash ? (size_t)(slash - auth) : strlen(auth);
    if (n >= hostlen)
      return -1;
    memcpy(host, auth, n);
    host[n] = '\0';
  }
  return host[0] ? 0 : -1;
}

static int verify_host_key(const char *url, const char *known_hosts,
                           char *err, size_t errlen) {
  ssh_session s = ssh_new();
  enum ssh_known_hosts_e st;
  char host[128];
  int port = 22;

  if (!s) {
    snprintf(err, errlen, "sftp host key: out of memory");
    return -1;
  }
  if (parse_host_port(url, host, sizeof host, &port, 22) != 0) {
    snprintf(err, errlen, "sftp host key: cannot read the host from the url");
    ssh_free(s);
    return -1;
  }
  ssh_options_set(s, SSH_OPTIONS_HOST, host);
  ssh_options_set(s, SSH_OPTIONS_PORT, &port);
  if (known_hosts && known_hosts[0])
    ssh_options_set(s, SSH_OPTIONS_KNOWNHOSTS, known_hosts);

  if (ssh_connect(s) != SSH_OK) {
    /* Unreachable is not a key verdict — say what happened, so the caller can tell "the bed
     * is down" from "the key is wrong". */
    snprintf(err, errlen, "sftp host key: cannot reach %s:%d (%s)", host, port, ssh_get_error(s));
    ssh_disconnect(s);
    ssh_free(s);
    return -1;
  }
  st = ssh_session_is_known_server(s);
  ssh_disconnect(s);
  ssh_free(s);

  switch (st) {
    case SSH_KNOWN_HOSTS_OK:
      return 0;
    case SSH_KNOWN_HOSTS_NOT_FOUND:
    case SSH_KNOWN_HOSTS_UNKNOWN:
      snprintf(err, errlen,
               "sftp host key: %s:%d is not in known_hosts (%s) — refusing before any "
               "password is sent; add the key, or pass options.knownHosts",
               host, port, known_hosts && known_hosts[0] ? known_hosts : "the default");
      return -1;
    case SSH_KNOWN_HOSTS_CHANGED:
      snprintf(err, errlen, "sftp host key: %s:%d CHANGED since it was recorded — refusing", host, port);
      return -1;
    default:
      snprintf(err, errlen, "sftp host key: %s:%d could not be verified (status %d)", host, port, (int)st);
      return -1;
  }
}

/* Task 5.3: splice `user[:password]@` into a COPY of the URL, in front of the authority.
 *
 * Verbatim, deliberately: ffmpeg's protocol clients hand the userinfo to the server as-is (it
 * does not unescape), so percent-encoding here would send a password the server never had.
 * What it does mean is that a credential containing a delimiter cannot be expressed this way,
 * and that is a refusal rather than a silent corruption.  A URL that already carries a
 * userinfo has it replaced — that is the point of injection, not an accident. */
static int splice_userinfo(const char *url, const struct demux_media_options *mo,
                           char *out, size_t outlen, char *err, size_t errlen) {
  const char *scheme, *auth, *slash, *at = NULL, *tail, *pass;
  size_t prefix;
  int n;

  if (!mo || !mo->user || !mo->user[0]) {   /* nothing injected */
    put(out, outlen, url);
    return 0;
  }
  if (strpbrk(mo->user, "@/?# ") || (mo->password && strpbrk(mo->password, "@/?# "))) {
    snprintf(err, errlen,
             "credential contains a URL delimiter (@ / ? # or space) — such a password "
             "cannot be carried in a URL; not sending it in a mangled form");
    return -1;
  }
  scheme = strstr(url, "://");
  if (!scheme) {
    snprintf(err, errlen, "credentials were given but the source is not a URL");
    return -1;
  }
  auth = scheme + 3;
  slash = strchr(auth, '/');
  for (const char *p = auth; *p && (!slash || p < slash); p++)
    if (*p == '@')
      at = p;

  prefix = (size_t)(auth - url);            /* "scheme://", kept verbatim */
  tail = at ? at + 1 : auth;                /* the authority, without any old userinfo */
  pass = (mo->password && mo->password[0]) ? mo->password : NULL;

  n = snprintf(out, outlen, "%.*s%s%s%s@%s",
               (int)prefix, url, mo->user, pass ? ":" : "", pass ? pass : "", tail);
  if (n < 0 || (size_t)n >= outlen) {
    snprintf(err, errlen, "url too long for the credential injection buffer");
    return -1;
  }
  return 0;
}

int demux_open(const char *url, struct demux_source *src, char *err, size_t errlen) {
  return demux_open_cancellable(url, src, NULL, err, errlen);
}

int demux_open_cancellable(const char *url, struct demux_source *src,
                           volatile int *cancel_flag, char *err, size_t errlen) {
  return demux_open_cancellable_opts(url, NULL, src, cancel_flag, err, errlen);
}

int demux_open_cancellable_opts(const char *url, const struct demux_media_options *mo,
                                struct demux_source *src, volatile int *cancel_flag,
                                char *err, size_t errlen) {
  struct smbp_parts pp;
  struct smb_target t;
  AVDictionary *opts = NULL;
  int is_smbp, ret;
  /* The injected-URL copy.  It exists only in this frame: nothing logs it, nothing stores it,
   * and it is what keeps the password out of p->url and out of every message above. */
  char effective[1400];
  const char *open_url = url;

  memset(src, 0, sizeof *src);
  src->cancel_flag = cancel_flag;   /* task 6.3b — the memset above made it NULL */
  err[0] = '\0';

  cyp_ensure_av_log();              /* task 5.2 — libavformat's warnings/errors into hilog */
  cyp_ensure_libssh();              /* task 5.2 — seed libssh's DRBG before its first handshake */

  if (!url || !url[0])
    FAIL("no url given");

  /* Task 5.3: credentials are spliced into a frame-local copy, so from here down the URL
   * that reaches libavformat carries them while every string that can escape this function
   * (p->url, err, the logs) still has the caller's original. */
  if (splice_userinfo(url, mo, effective, sizeof effective, err, errlen) != 0)
    return -1;   /* the reason is already in err — nothing was opened */
  if (mo && mo->user && mo->user[0])
    open_url = effective;

  is_smbp = (strncmp(open_url, SMBP_PREFIX, strlen(SMBP_PREFIX)) == 0);

  /* Task 5.3 (spec SMB 共享协议): the OLD smb:// prefix (the source project's libsmbclient
   * spelling — the BREAKING change to smbp://) must answer a DISTINGUISHABLE error that
   * NAMES the replacement, not FFmpeg's generic "Protocol not found".  The check lands
   * before the open, so it costs no round-trip. */
  if (!is_smbp && strncmp(open_url, "smb://", 6) == 0)
    FAIL("protocol smb:// is not supported (the source project's libsmbclient spelling) — "
         "use smbp:// (the libsmb2 bridge) instead");

  src->fmt = avformat_alloc_context();
  if (!src->fmt)
    FAIL("out of memory");

  /* Task 6.3: arm the deadline before the first blocking call.  The callback's opaque is
   * this struct, whose lifetime already outlives the open (the caller closes it). */
  src->fmt->interrupt_callback.callback = open_interrupt;
  src->fmt->interrupt_callback.opaque = src;
  if (!is_smbp && is_network_url(open_url))
    src->open_deadline_us = av_gettime_relative() + CYP_NET_OPEN_TIMEOUT_US;

  if (is_smbp) {
    if (parse_smbp(open_url, &pp, err, errlen) != 0) {   /* parse wrote the reason */
      avformat_free_context(src->fmt);
      src->fmt = NULL;
      return -1;
    }

    memset(&t, 0, sizeof t);
    t.server = pp.server;
    t.share = pp.share;
    t.path = pp.path;
    t.user = pp.user[0] ? pp.user : NULL;
    t.password = pp.password[0] ? pp.password : NULL;
    t.timeout_s = 10;

    src->bridge = avio_smbp_open(&t, err, errlen);
    if (!src->bridge) {
      avformat_free_context(src->fmt);
      src->fmt = NULL;
      return -1;
    }

    src->fmt->pb = src->bridge;
    src->fmt->flags |= AVFMT_FLAG_CUSTOM_IO;   /* load-bearing — see the file header */
  }

  /* Task 5.3 (measured 2026-11-01): the demo's one-click regression got appfreeze'd on this
   * VM — a hung RTSP connect blocked the main thread ~9 s and the system's main-thread
   * freeze threshold (~6 s) killed the process mid-run.  Network opens get a bounded socket
   * timeout (µs — the tcp/tls/rtsp layers all honour "timeout") so every case reports inside
   * the window.  Local paths and the smbp bridge (its own 10 s) are untouched.
   * Task 6.3 dropped it to 2 s, the same window as the deadline above: the option alone
   * never covered DNS, and a 5 s connect already outlived the watchdog. */
  if (!is_smbp && (strncmp(open_url, "http", 4) == 0 || strncmp(open_url, "rtmp", 4) == 0 ||
                   strncmp(open_url, "rtsp", 4) == 0 || strncmp(open_url, "sftp", 4) == 0))
    av_dict_set(&opts, "timeout", "2000000", 0);

  /* Task 5.3: host-key verification is ours (see verify_host_key) — ffmpeg's sftp has no
   * switch for it, so it runs before avformat is handed the URL at all. */
  if (mo && mo->verify_host && strncmp(open_url, "sftp://", 7) == 0) {
    if (verify_host_key(open_url, mo->known_hosts, err, errlen) != 0) {
      demux_close(src);
      return -1;
    }
  }

  /* url is NULL on the bridge path: the input is already open, it is just not a URL. */
  ret = avformat_open_input(&src->fmt, is_smbp ? NULL : open_url, NULL, &opts);
  av_dict_free(&opts);   /* unconsumed entries stay ours on every path */
  if (ret < 0) {
    if (src->open_cancelled)
      snprintf(err, errlen, "open cancelled by the caller");
    else if (src->open_timed_out)
      snprintf(err, errlen, "network open timed out after %d ms (no answer from the host)",
               CYP_NET_OPEN_TIMEOUT_US / 1000);
    else
      snprintf(err, errlen, "avformat_open_input failed (%d)", ret);
    demux_close(src);
    return -1;
  }

  ret = avformat_find_stream_info(src->fmt, NULL);
  if (ret < 0) {
    if (src->open_cancelled)
      snprintf(err, errlen, "open cancelled by the caller");
    else if (src->open_timed_out)
      snprintf(err, errlen, "network open timed out after %d ms (stream info never arrived)",
               CYP_NET_OPEN_TIMEOUT_US / 1000);
    else
      snprintf(err, errlen, "avformat_find_stream_info failed (%d)", ret);
    demux_close(src);
    return -1;
  }

  /* The open is done; the session's reads belong to the caller's loop, not to a deadline. */
  src->open_deadline_us = 0;
  src->fmt->interrupt_callback.callback = NULL;
  src->fmt->interrupt_callback.opaque = NULL;

  return 0;

fail:
  demux_close(src);   /* nothing is set yet after the FAILs above, so this is a no-op */
  return -1;
}

int demux_probe(const char *url, struct demux_info *out, char *err, size_t errlen) {
  struct demux_source src;
  int i;

  memset(out, 0, sizeof *out);
  out->duration_us = DEMUX_NO_DURATION;

  if (demux_open(url, &src, err, errlen) != 0)   /* demux_open wrote the reason */
    return -1;

  put(out->container, sizeof out->container,
      src.fmt->iformat ? src.fmt->iformat->name : NULL);
  out->duration_us = (src.fmt->duration == AV_NOPTS_VALUE)
                         ? DEMUX_NO_DURATION
                         : (long long)src.fmt->duration;

  out->nb_streams = src.fmt->nb_streams > DEMUX_MAX_STREAMS
                        ? DEMUX_MAX_STREAMS
                        : src.fmt->nb_streams;
  for (i = 0; i < (int)out->nb_streams; i++)
    fill_stream(&out->streams[i], src.fmt->streams[i]);

  demux_close(&src);
  return 0;
}
