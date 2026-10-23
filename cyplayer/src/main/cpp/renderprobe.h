/*
 * Task 2.4's spike — the same question task 2.3's probe asked, one layer down: can THIS device
 * run the EGL/GLES path D4 commits to, or is the emulator (again) ladder-only?
 *
 * The static facts so far (2026-10-23): the SDK sysroot has EGL/GLESv2 headers and stub libs for
 * both abis, and the emulator answers stat-by-name: /system/lib64/libEGL.so yes,
 * /system/lib64/ndk/libGLESv2.so yes, libnative_window.so NOT found in any of the usual places
 * (directory listings are permission-denied from the shell, so this is stat-by-name, not a full
 * listing).  libnative_window.so is what turns an XComponent's surfaceId into an EGL window —
 * if it cannot load at runtime, the render layer must not link it, and the emulator cannot run
 * the D4 path at all.
 *
 * So the probe dlopens (never links — a link-time dependency on a missing lib would take the
 * whole .so down with it) and then walks the chain the render layer will actually walk:
 * eglGetDisplay -> eglInitialize -> eglChooseConfig -> pbuffer -> context -> makeCurrent ->
 * glGetString -> clear -> readPixels.  A GL stack that loads but cannot rasterize is exactly as
 * useful as one that is missing, so the probe ends in a pixel, not a handle.
 *
 * FIRST RUN, 2026-10-23, dlsym-only path: every call answered success (dlopen x3, initialize
 * 1.5, chooseConfig, pbuffer, context, makeCurrent) and every pixel answer was empty —
 * glGetString NULL, clear-then-readback (0,0,0,0).  The probe then grew the eglGetProcAddress
 * path (the canonical one for ES2 entry points) plus glGetError and glGetIntegerv(GL_VIEWPORT),
 * to tell "the .so exports stubs and the proc-address path is real" from "the whole stack is a
 * stub that answers calls and rasterizes nothing" — the 2.3 pattern one layer down.
 */
#ifndef CYPLAYER_RENDERPROBE_H
#define CYPLAYER_RENDERPROBE_H

#define RP_STR 64

struct renderprobe_result {
  int dlopen_egl;             /* 1 = dlopen ok; these three are the link-time question */
  int dlopen_gles2;
  int dlopen_nativewindow;
  int egl_initialize;         /* 1 = ok */
  int egl_major, egl_minor;
  int choose_config;          /* configs found */
  int pbuffer;                /* 1 = created */
  int context;                /* 1 = created AND current */
  char gl_version[RP_STR], gl_vendor[RP_STR], gl_renderer[RP_STR];
  int clear_readback_ok;      /* 1 = the center pixel came back the clear green */
  /* The liveness check (added after the first run, which answered calls but not pixels): the
   * error the clear leaves behind, and the viewport a real 64x64 pbuffer context reports. */
  int gl_error_after_clear;   /* GLenum; 0 = GL_NO_ERROR */
  char viewport_str[32];      /* expect "0,0,64,64" on a live context */
  char note[128];             /* where it stopped, if anywhere */
};

void renderprobe_run(struct renderprobe_result *out);

#endif /* CYPLAYER_RENDERPROBE_H */
