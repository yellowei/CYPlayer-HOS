/*
 * Task 2.4's spike — see renderprobe.h for the question.
 *
 * Everything here is dlopen/dlsym on purpose: the sysroot stubs say the link would succeed, and
 * a link-time dependency on a library the emulator cannot load would take the whole .so down —
 * the probe would answer nothing because the test process would not start.  So the probe asks
 * the runtime the same questions the render layer will ask it, and answers in pixels.
 */
#include "renderprobe.h"

#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

#include <EGL/egl.h>
#include <GLES2/gl2.h>

/* The functions, resolved by hand.  Types are the headers'; the symbols are the runtime's.
 * The GL entry points are tried through eglGetProcAddress FIRST (measured 2026-10-23, first
 * run: dlsym'd entry points answer calls — makeCurrent says yes — but glGetString answers NULL
 * and a clear does not rasterize; the proc-address path is the canonical one for ES2 and the
 * discriminator between "the .so exports stubs" and "the stack is a stub"). */
typedef void *(*fn_eglGetProcAddress)(const char *);
typedef EGLDisplay (*fn_eglGetDisplay)(EGLNativeDisplayType);
typedef EGLBoolean (*fn_eglInitialize)(EGLDisplay, EGLint *, EGLint *);
typedef EGLBoolean (*fn_eglChooseConfig)(EGLDisplay, const EGLint *, EGLConfig *, EGLint, EGLint *);
typedef EGLSurface (*fn_eglCreatePbufferSurface)(EGLDisplay, EGLConfig, const EGLint *);
typedef EGLContext (*fn_eglCreateContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint *);
typedef EGLBoolean (*fn_eglMakeCurrent)(EGLDisplay, EGLSurface, EGLSurface, EGLContext);
typedef EGLBoolean (*fn_eglDestroyContext)(EGLDisplay, EGLContext);
typedef EGLBoolean (*fn_eglDestroySurface)(EGLDisplay, EGLSurface);
typedef EGLBoolean (*fn_eglTerminate)(EGLDisplay);
typedef const unsigned char *(*fn_glGetString)(GLenum);
typedef void (*fn_glClearColor)(GLfloat, GLfloat, GLfloat, GLfloat);
typedef void (*fn_glClear)(GLenum);
typedef void (*fn_glReadPixels)(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void *);
typedef GLenum (*fn_glGetError)(void);
typedef void (*fn_glGetIntegerv)(GLenum, GLint *);

/* Resolve a GL entry point: proc-address first, dlsym second.  Returns NULL only if both miss. */
static void *gl_sym(fn_eglGetProcAddress getproc, void *hgles2, const char *name) {
  void *p = getproc ? getproc(name) : NULL;
  if (p)
    return p;
  return dlsym(hgles2, name);
}

void renderprobe_run(struct renderprobe_result *out) {
  static const EGLint CFG[] = { EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
                                EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_NONE };
  static const EGLint PB[] = { EGL_WIDTH, 64, EGL_HEIGHT, 64, EGL_NONE };
  static const EGLint CTX[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
  void *hegl = NULL, *hgl = NULL, *hnw = NULL;
  fn_eglGetDisplay p_getdisplay;
  fn_eglInitialize p_initialize;
  fn_eglChooseConfig p_chooseconfig;
  fn_eglCreatePbufferSurface p_createpbuffer;
  fn_eglCreateContext p_createcontext;
  fn_eglMakeCurrent p_makecurrent;
  fn_eglDestroyContext p_destroycontext;
  fn_eglDestroySurface p_destroysurface;
  fn_eglTerminate p_terminate;
  fn_eglGetProcAddress p_getproc;
  fn_glGetString p_glgetstring;
  fn_glClearColor p_glclearcolor;
  fn_glClear p_glclear;
  fn_glReadPixels p_glreadpixels;
  fn_glGetError p_glgeterror;
  fn_glGetIntegerv p_glgetintegerv;
  EGLDisplay dpy;
  EGLConfig cfg;
  EGLSurface surf = EGL_NO_SURFACE;
  EGLContext ctx = EGL_NO_CONTEXT;
  EGLint ncfg = 0;
  unsigned char px[4];

  memset(out, 0, sizeof *out);

  hegl = dlopen("libEGL.so", RTLD_NOW | RTLD_LOCAL);
  hgl = dlopen("libGLESv2.so", RTLD_NOW | RTLD_LOCAL);
  hnw = dlopen("libnative_window.so", RTLD_NOW | RTLD_LOCAL);
  out->dlopen_egl = hegl ? 1 : 0;
  out->dlopen_gles2 = hgl ? 1 : 0;
  out->dlopen_nativewindow = hnw ? 1 : 0;
  if (hnw && dlsym(hnw, "OH_NativeWindow_CreateNativeWindowFromSurfaceId"))
    snprintf(out->note, sizeof out->note, "nativewindow symbol ok");
  else if (hnw)
    snprintf(out->note, sizeof out->note, "nativewindow loaded, symbol missing");

  if (!hegl || !hgl) {
    snprintf(out->note, sizeof out->note, "stopped: dlopen failed (egl=%d gles2=%d)",
             out->dlopen_egl, out->dlopen_gles2);
    goto cleanup;
  }

  p_getdisplay = (fn_eglGetDisplay)dlsym(hegl, "eglGetDisplay");
  p_initialize = (fn_eglInitialize)dlsym(hegl, "eglInitialize");
  p_chooseconfig = (fn_eglChooseConfig)dlsym(hegl, "eglChooseConfig");
  p_createpbuffer = (fn_eglCreatePbufferSurface)dlsym(hegl, "eglCreatePbufferSurface");
  p_createcontext = (fn_eglCreateContext)dlsym(hegl, "eglCreateContext");
  p_makecurrent = (fn_eglMakeCurrent)dlsym(hegl, "eglMakeCurrent");
  p_destroycontext = (fn_eglDestroyContext)dlsym(hegl, "eglDestroyContext");
  p_destroysurface = (fn_eglDestroySurface)dlsym(hegl, "eglDestroySurface");
  p_terminate = (fn_eglTerminate)dlsym(hegl, "eglTerminate");
  p_getproc = (fn_eglGetProcAddress)dlsym(hegl, "eglGetProcAddress");
  p_glgetstring = (fn_glGetString)gl_sym(p_getproc, hgl, "glGetString");
  p_glclearcolor = (fn_glClearColor)gl_sym(p_getproc, hgl, "glClearColor");
  p_glclear = (fn_glClear)gl_sym(p_getproc, hgl, "glClear");
  p_glreadpixels = (fn_glReadPixels)gl_sym(p_getproc, hgl, "glReadPixels");
  p_glgeterror = (fn_glGetError)gl_sym(p_getproc, hgl, "glGetError");
  p_glgetintegerv = (fn_glGetIntegerv)gl_sym(p_getproc, hgl, "glGetIntegerv");
  if (!p_getdisplay || !p_initialize || !p_chooseconfig || !p_createpbuffer ||
      !p_createcontext || !p_makecurrent || !p_glgetstring || !p_glclearcolor || !p_glclear ||
      !p_glreadpixels || !p_glgeterror || !p_glgetintegerv) {
    snprintf(out->note, sizeof out->note, "stopped: a dlsym came back NULL");
    goto cleanup;
  }

  dpy = p_getdisplay(EGL_DEFAULT_DISPLAY);
  if (dpy == EGL_NO_DISPLAY) {
    snprintf(out->note, sizeof out->note, "stopped: eglGetDisplay");
    goto cleanup;
  }
  if (!p_initialize(dpy, &out->egl_major, &out->egl_minor)) {
    snprintf(out->note, sizeof out->note, "stopped: eglInitialize");
    goto cleanup;
  }
  out->egl_initialize = 1;

  if (!p_chooseconfig(dpy, CFG, &cfg, 1, &ncfg) || ncfg < 1) {
    snprintf(out->note, sizeof out->note, "stopped: eglChooseConfig (%d found)", ncfg);
    goto cleanup;
  }
  out->choose_config = (int)ncfg;

  surf = p_createpbuffer(dpy, cfg, PB);
  if (surf == EGL_NO_SURFACE) {
    snprintf(out->note, sizeof out->note, "stopped: eglCreatePbufferSurface");
    goto cleanup;
  }
  out->pbuffer = 1;

  ctx = p_createcontext(dpy, cfg, EGL_NO_CONTEXT, CTX);
  if (ctx == EGL_NO_CONTEXT) {
    snprintf(out->note, sizeof out->note, "stopped: eglCreateContext");
    goto cleanup;
  }
  if (!p_makecurrent(dpy, surf, surf, ctx)) {
    snprintf(out->note, sizeof out->note, "stopped: eglMakeCurrent");
    goto cleanup;
  }
  out->context = 1;

  snprintf(out->gl_version, sizeof out->gl_version, "%s", (const char *)p_glgetstring(GL_VERSION));
  snprintf(out->gl_vendor, sizeof out->gl_vendor, "%s", (const char *)p_glgetstring(GL_VENDOR));
  snprintf(out->gl_renderer, sizeof out->gl_renderer, "%s", (const char *)p_glgetstring(GL_RENDERER));

  /* The answer is a pixel, not a handle: clear to green, read the center back.  A stack that
   * loads and rasterizes answers (0,255,0,255); one that loads and lies answers black. */
  p_glclearcolor(0.0f, 1.0f, 0.0f, 1.0f);
  p_glclear(GL_COLOR_BUFFER_BIT);
  out->gl_error_after_clear = (int)p_glgeterror();
  {
    GLint vp[4] = { -1, -1, -1, -1 };
    p_glgetintegerv(GL_VIEWPORT, vp);
    snprintf(out->viewport_str, sizeof out->viewport_str, "%d,%d,%d,%d",
             (int)vp[0], (int)vp[1], (int)vp[2], (int)vp[3]);
  }
  p_glreadpixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
  out->clear_readback_ok = (px[0] == 0 && px[1] == 255 && px[2] == 0 && px[3] == 255) ? 1 : 0;
  if (!out->clear_readback_ok)
    snprintf(out->note, sizeof out->note, "readback got (%u,%u,%u,%u)", px[0], px[1], px[2], px[3]);

  p_makecurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  if (out->context)
    p_destroycontext(dpy, ctx);
  if (out->pbuffer)
    p_destroysurface(dpy, surf);
  if (out->egl_initialize)
    p_terminate(dpy);

cleanup:
  if (hnw)
    dlclose(hnw);
  if (hgl)
    dlclose(hgl);
  if (hegl)
    dlclose(hegl);
}
