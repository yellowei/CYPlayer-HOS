/*
 * Task 2.8 — the lock the source project handed to its callers (see ffmain.h for the
 * whole argument; this file is just the lock and the call).
 */
#include "ffmain.h"

#include <stdio.h>
#include <string.h>
#include <pthread.h>

#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

/* fftools/ffmpeg.c's main — called here as a library function.  The source project's
 * "ffmpeg_main" was itself a rename patch on 3.4.2-era fftools; the spec asks for
 * equivalence (等价于 ffmpeg_main(argc, argv)), not for the symbol name, so we keep
 * fftools' own main and call it.  Hidden visibility inside the delivered .so (FFmpeg's
 * extra-cflags); this file is in the same .so, which is exactly why that is fine — and
 * the binary link still finds its entry point, so the built ffmpeg stays a real CLI. */
int main(int argc, char **argv);

/* The D7 lock.  One mutex, library-internal, held for the whole ffmpeg_main call:
 * fftools' option-parsing state is per-process, so two commands never run at once.
 * PTHREAD_MUTEX_INITIALIZER because there is no init order to trust — the NAPI layer can
 * get its first call before anything else in this file has run. */
static pthread_mutex_t ffmain_lock = PTHREAD_MUTEX_INITIALIZER;

int ffmain_run(int argc, char **argv, char *err, size_t errlen) {
  int rc;

  if (err)
    err[0] = '\0';
  if (argc < 2 || !argv || !argv[0]) {
    if (err)
      snprintf(err, errlen, "ffmpeg_main needs a program name and at least one argument");
    return -1;
  }

  pthread_mutex_lock(&ffmain_lock);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
               "ffmain: run %{public}d args (locked)", argc);
  rc = main(argc, argv);
  pthread_mutex_unlock(&ffmain_lock);
  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "ffmain: exit %{public}d", rc);

  return rc;
}
