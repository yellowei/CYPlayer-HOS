/*
 * Task 2.4's render layer — see render_gles.h for the shape and for the one rule the spike paid
 * for (GL entry points via eglGetProcAddress, never dlsym — measured 2026-10-23).
 *
 * EGL is linked normally (its runtime lib is real); GLES is not linked at all — every entry
 * point is fetched once at context-creation time from the proc-address path and called through
 * a pointer.  The sysroot's libGLESv2 stub would resolve at link time and lie at run time on
 * the emulator; the proc-address path is the canonical one for ES2 and works on both.
 */
#include "render_gles.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

#include <EGL/egl.h>
#include <GLES2/gl2.h>
#include <native_window/external_window.h>   /* OH_NativeWindow_DestroyNativeWindow — for owned windows */

#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xC123
#define LOG_TAG    "cyplayer"

/* ES3-era constants the ES2 header does not define; the emulator's context is ES 3.2 (measured),
 * so these are real here — and the values are the registry's, not guesses. */
#ifndef GL_R8
#define GL_R8 0x8229
#endif
#ifndef GL_RED
#define GL_RED 0x1903
#endif
#ifndef GL_UNPACK_ROW_LENGTH
#define GL_UNPACK_ROW_LENGTH 0x00CF
#endif

/* The entry points, fetched via eglGetProcAddress.  Types are the headers'. */
typedef void   (*fn_glGenTextures)(GLsizei, GLuint *);
typedef void   (*fn_glActiveTexture)(GLenum);
typedef void   (*fn_glBindTexture)(GLenum, GLuint);
typedef void   (*fn_glTexImage2D)(GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum, GLenum,
                                  const void *);
typedef void   (*fn_glTexParameteri)(GLenum, GLenum, GLint);
typedef void   (*fn_glPixelStorei)(GLenum, GLint);
typedef GLuint (*fn_glCreateShader)(GLenum);
typedef void   (*fn_glShaderSource)(GLuint, GLsizei, const char *const *, const GLint *);
typedef void   (*fn_glCompileShader)(GLuint);
typedef GLuint (*fn_glCreateProgram)(void);
typedef void   (*fn_glAttachShader)(GLuint, GLuint);
typedef void   (*fn_glLinkProgram)(GLuint);
typedef void   (*fn_glUseProgram)(GLuint);
typedef GLint  (*fn_glGetAttribLocation)(GLuint, const char *);
typedef GLint  (*fn_glGetUniformLocation)(GLuint, const char *);
typedef void   (*fn_glEnableVertexAttribArray)(GLuint);
typedef void   (*fn_glVertexAttribPointer)(GLuint, GLint, GLenum, GLboolean, GLsizei, const void *);
typedef void   (*fn_glUniform1i)(GLint, GLint);
typedef void   (*fn_glUniform2f)(GLint, GLfloat, GLfloat);
typedef void   (*fn_glDrawArrays)(GLenum, GLint, GLsizei);
typedef void   (*fn_glClearColor)(GLfloat, GLfloat, GLfloat, GLfloat);
typedef void   (*fn_glClear)(GLenum);
typedef void   (*fn_glViewport)(GLint, GLint, GLsizei, GLsizei);
typedef const unsigned char *(*fn_glGetString)(GLenum);
typedef void   (*fn_glGetShaderiv)(GLuint, GLenum, GLint *);
typedef void   (*fn_glGetProgramiv)(GLuint, GLenum, GLint *);
typedef void   (*fn_glReadPixels)(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void *);
typedef GLenum (*fn_glGetError)(void);   /* task 5.5: the readback's error check */

static fn_glGenTextures          p_glGenTextures;
static fn_glActiveTexture        p_glActiveTexture;
static fn_glBindTexture          p_glBindTexture;
static fn_glTexImage2D           p_glTexImage2D;
static fn_glTexParameteri        p_glTexParameteri;
static fn_glPixelStorei          p_glPixelStorei;
static fn_glCreateShader         p_glCreateShader;
static fn_glShaderSource         p_glShaderSource;
static fn_glCompileShader        p_glCompileShader;
static fn_glCreateProgram        p_glCreateProgram;
static fn_glAttachShader         p_glAttachShader;
static fn_glLinkProgram          p_glLinkProgram;
static fn_glUseProgram           p_glUseProgram;
static fn_glGetAttribLocation    p_glGetAttribLocation;
static fn_glGetUniformLocation   p_glGetUniformLocation;
static fn_glEnableVertexAttribArray p_glEnableVertexAttribArray;
static fn_glVertexAttribPointer  p_glVertexAttribPointer;
static fn_glUniform1i            p_glUniform1i;
static fn_glUniform2f            p_glUniform2f;
static fn_glDrawArrays           p_glDrawArrays;
static fn_glClearColor           p_glClearColor;
static fn_glClear                p_glClear;
static fn_glViewport             p_glViewport;
static fn_glGetString            p_glGetString;
static fn_glGetShaderiv          p_glGetShaderiv;
static fn_glGetProgramiv         p_glGetProgramiv;
static fn_glReadPixels           p_glReadPixels;   /* task 5.5's screenshot readback */
static fn_glGetError             p_glGetError;     /* task 5.5: the readback's error check */

#define FETCH(n) do { *(void **)&p_##n = eglGetProcAddress(#n); if (!p_##n) { \
    snprintf(err, errlen, "eglGetProcAddress(%s) answered NULL", #n); return -1; } } while (0)

static const char *VS =
  "attribute vec2 a_pos;\n"
  "attribute vec2 a_tex;\n"
  "uniform vec2 u_scale;\n"
  "varying vec2 v_tex;\n"
  "void main() {\n"
  "  gl_Position = vec4(a_pos * u_scale, 0.0, 1.0);\n"
  "  v_tex = a_tex;\n"
  "}\n";

/* BT.601 limited range — the matrix the goldens' encoder path produced (testsrc through
 * swscale at SD size).  The emulator rasterizes for real, so the picture that comes out is the
 * picture the demo shows; the screenshot verification compares against the reference tool's own
 * extracted frames. */
static const char *FS =
  "precision mediump float;\n"
  "varying vec2 v_tex;\n"
  "uniform sampler2D u_y;\n"
  "uniform sampler2D u_u;\n"
  "uniform sampler2D u_v;\n"
  "void main() {\n"
  "  float y = texture2D(u_y, v_tex).r * 255.0;\n"
  "  float cb = texture2D(u_u, v_tex).r * 255.0 - 128.0;\n"
  "  float cr = texture2D(u_v, v_tex).r * 255.0 - 128.0;\n"
  "  float Y = (y - 16.0) * 1.164;\n"
  "  float r = Y + 1.596 * cr;\n"
  "  float g = Y - 0.392 * cb - 0.813 * cr;\n"
  "  float b = Y + 2.017 * cb;\n"
  "  gl_FragColor = vec4(clamp(r, 0.0, 255.0) / 255.0, clamp(g, 0.0, 255.0) / 255.0, "
  "clamp(b, 0.0, 255.0) / 255.0, 1.0);\n"
  "}\n";

/* (pos, tex) interleaved, TRIANGLE_STRIP.  The scale applies to pos only — the texcoords stay
 * 0..1 across the visible quad, which is what makes the three modes one uniform instead of
 * three viewports. */
static const float QUAD[] = {
  -1.0f, -1.0f, 0.0f, 0.0f,
   1.0f, -1.0f, 1.0f, 0.0f,
  -1.0f,  1.0f, 0.0f, 1.0f,
   1.0f,  1.0f, 1.0f, 1.0f,
};

struct renderer {
  EGLDisplay dpy;
  EGLConfig  cfg;
  EGLContext ctx;
  EGLSurface surf;                 /* built by the gl thread from win */
  struct OHNativeWindow *win;      /* set by the ArkUI thread; consumed by the gl thread */
  unsigned int win_w, win_h;
  int attached;                    /* window stored (ArkUI thread writes, gl thread reads) */
  int owns_window;                 /* 1 = we created it (the surfaceId path); detach destroys it */
  int gl_ready;                    /* shaders + textures built (gl thread only) */
  void (*shot_hook)(struct renderer *r, void *arg);   /* task 5.5: called before the swap */
  void *shot_hook_arg;
  int mode;
  GLuint prog;
  GLint a_pos, a_tex, u_scale, u_y, u_u, u_v;
  GLuint tex[3];
  pthread_t gl_thread;             /* the thread the context is current on (the playback thread) */
  pthread_mutex_t m;               /* guards win/attached/mode across threads */
};

int renderer_create(struct renderer **out, char *err, size_t errlen) {
  struct renderer *r = calloc(1, sizeof *r);
  EGLint major = 0, minor = 0, n = 0;
  static const EGLint CFG[] = { EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
                                EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_NONE };
  static const EGLint CTX[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };

  err[0] = '\0';
  if (!r) { snprintf(err, errlen, "out of memory"); return -1; }
  pthread_mutex_init(&r->m, NULL);

  /* EGL linked normally — the runtime lib is real (the probe walked it).  Config chosen for
   * WINDOW_BIT because this layer draws to a window; the probe's pbuffer path proved the stack
   * rasterizes, the window path is what the demo runs. */
  r->dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
  if (r->dpy == EGL_NO_DISPLAY) { snprintf(err, errlen, "eglGetDisplay"); free(r); return -1; }
  if (!eglInitialize(r->dpy, &major, &minor)) { snprintf(err, errlen, "eglInitialize"); free(r); return -1; }
  if (!eglChooseConfig(r->dpy, CFG, &r->cfg, 1, &n) || n < 1) {
    snprintf(err, errlen, "eglChooseConfig (window-capable)"); free(r); return -1;
  }

  /* The GL entry points — the measured rule, fetched once while no context is needed yet. */
  FETCH(glGenTextures); FETCH(glActiveTexture); FETCH(glBindTexture); FETCH(glTexImage2D); FETCH(glTexParameteri);
  FETCH(glPixelStorei); FETCH(glCreateShader); FETCH(glShaderSource); FETCH(glCompileShader);
  FETCH(glCreateProgram); FETCH(glAttachShader); FETCH(glLinkProgram); FETCH(glUseProgram);
  FETCH(glGetAttribLocation); FETCH(glGetUniformLocation); FETCH(glEnableVertexAttribArray);
  FETCH(glVertexAttribPointer); FETCH(glUniform1i); FETCH(glUniform2f); FETCH(glDrawArrays);
  FETCH(glClearColor); FETCH(glClear); FETCH(glViewport); FETCH(glGetString);
  FETCH(glGetShaderiv); FETCH(glGetProgramiv); FETCH(glReadPixels); FETCH(glGetError);

  r->ctx = eglCreateContext(r->dpy, r->cfg, EGL_NO_CONTEXT, CTX);
  if (r->ctx == EGL_NO_CONTEXT) { snprintf(err, errlen, "eglCreateContext"); free(r); return -1; }

  *out = r;
  return 0;
}

int renderer_attach(struct renderer *r, struct OHNativeWindow *win, unsigned int w,
                    unsigned int h, int owns, char *err, size_t errlen) {
  err[0] = '\0';
  pthread_mutex_lock(&r->m);
  r->win = win;
  r->win_w = w;
  r->win_h = h;
  r->owns_window = owns;
  r->attached = 1;
  pthread_mutex_unlock(&r->m);
  return 0;
}

void renderer_detach(struct renderer *r) {
  pthread_mutex_lock(&r->m);
  if (r->owns_window && r->win)
    OH_NativeWindow_DestroyNativeWindow(r->win);
  r->owns_window = 0;
  r->attached = 0;
  r->win = NULL;
  pthread_mutex_unlock(&r->m);
}

int renderer_has_window(struct renderer *r) {
  int has;
  pthread_mutex_lock(&r->m);
  has = r->attached && r->win ? 1 : 0;
  pthread_mutex_unlock(&r->m);
  return has;
}

void renderer_set_mode(struct renderer *r, int mode) {
  pthread_mutex_lock(&r->m);
  r->mode = mode;
  pthread_mutex_unlock(&r->m);
}

/* Task 5.5: the shot hook (render_gles.h).  Stored plain — the gl thread reads it at draw;
 * the setter runs from the JS thread at prepare, before the loop's first draw, so the flows
 * at hand need no lock (the hook lands on the renderer the draw will use). */
void renderer_set_shot_hook(struct renderer *r, renderer_shot_hook hook, void *arg) {
  r->shot_hook = hook;
  r->shot_hook_arg = arg;
}

/* Build the EGL window surface + shaders + textures.  Runs on the gl thread (the playback
 * thread) — the first draw after an attach. */
static int gl_init(struct renderer *r, char *err, size_t errlen) {
  GLuint vs, fs;
  GLint ok = 0;

  err[0] = '\0';
  r->surf = eglCreateWindowSurface(r->dpy, r->cfg, (EGLNativeWindowType)r->win, NULL);
  if (r->surf == EGL_NO_SURFACE) { snprintf(err, errlen, "eglCreateWindowSurface"); return -1; }
  if (!eglMakeCurrent(r->dpy, r->surf, r->surf, r->ctx)) {
    snprintf(err, errlen, "eglMakeCurrent"); return -1;
  }

  vs = p_glCreateShader(GL_VERTEX_SHADER);
  p_glShaderSource(vs, 1, &VS, NULL);
  p_glCompileShader(vs);
  p_glGetShaderiv(vs, GL_COMPILE_STATUS, &ok);
  if (!ok) { snprintf(err, errlen, "vertex shader did not compile"); return -1; }
  fs = p_glCreateShader(GL_FRAGMENT_SHADER);
  p_glShaderSource(fs, 1, &FS, NULL);
  p_glCompileShader(fs);
  p_glGetShaderiv(fs, GL_COMPILE_STATUS, &ok);
  if (!ok) { snprintf(err, errlen, "fragment shader did not compile"); return -1; }
  r->prog = p_glCreateProgram();
  p_glAttachShader(r->prog, vs);
  p_glAttachShader(r->prog, fs);
  p_glLinkProgram(r->prog);
  p_glGetProgramiv(r->prog, GL_LINK_STATUS, &ok);
  if (!ok) { snprintf(err, errlen, "program did not link"); return -1; }
  r->a_pos = p_glGetAttribLocation(r->prog, "a_pos");
  r->a_tex = p_glGetAttribLocation(r->prog, "a_tex");
  r->u_scale = p_glGetUniformLocation(r->prog, "u_scale");
  r->u_y = p_glGetUniformLocation(r->prog, "u_y");
  r->u_u = p_glGetUniformLocation(r->prog, "u_u");
  r->u_v = p_glGetUniformLocation(r->prog, "u_v");

  p_glGenTextures(3, r->tex);
  for (int i = 0; i < 3; i++) {
    p_glBindTexture(GL_TEXTURE_2D, r->tex[i]);
    p_glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    p_glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    p_glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    p_glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  }
  p_glUseProgram(r->prog);
  p_glUniform1i(r->u_y, 0);
  p_glUniform1i(r->u_u, 1);
  p_glUniform1i(r->u_v, 2);

  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "render gl_init: gl '%{public}s'",
               (const char *)p_glGetString(GL_VERSION));
  r->gl_ready = 1;
  return 0;
}

int renderer_draw(struct renderer *r, const unsigned char *y, int ystride,
                  const unsigned char *u, int ustride, const unsigned char *v, int vstride,
                  int w, int h) {
  char err[128];
  double win_aspect, frame_aspect;
  double sx, sy;                   /* the mode's per-axis scale — hoisted for the draw log */
  unsigned int win_w, win_h;
  int mode;

  pthread_mutex_lock(&r->m);
  if (!r->attached || !r->win) { pthread_mutex_unlock(&r->m); return -1; }
  win_w = r->win_w; win_h = r->win_h; mode = r->mode;
  pthread_mutex_unlock(&r->m);

  /* EGL contexts are thread-bound.  The first playback thread makes the context current in
   * gl_init; when it exits and a NEW thread takes the renderer over (playback is
   * single-instance, so the old one is joined first), the context must be re-bound here —
   * measured 2026-10-23: without this, the second playback's every swap fails (the context was
   * still current on the dead first thread, so GL commands went nowhere). */
  if (!r->gl_ready) {
    if (gl_init(r, err, sizeof err) != 0) {
      OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "render gl_init: %{public}s", err);
      return -1;
    }
    r->gl_thread = pthread_self();   /* gl_init made the context current on this thread */
  } else if (pthread_equal(r->gl_thread, pthread_self()) == 0) {
    /* A new playback thread took the renderer over (the previous one was joined — playback is
     * single-instance).  The context is thread-bound, AND the window surface's buffer queue is
     * bound to the thread that created it: measured 2026-10-23, after the first playback thread
     * exits, makeCurrent on the new thread succeeds but every swap fails (queueBuffer lands on
     * the dead thread's async binding).  So the surface is rebuilt HERE, on this thread, before
     * the context is re-bound to it.  Textures and the program are context objects — they
     * survive; only the surface is thread-tied. */
    EGLSurface old = r->surf;
    eglMakeCurrent(r->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, r->ctx);
    if (old != EGL_NO_SURFACE)
      eglDestroySurface(r->dpy, old);
    r->surf = eglCreateWindowSurface(r->dpy, r->cfg, (EGLNativeWindowType)r->win, NULL);
    if (r->surf == EGL_NO_SURFACE) {
      OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                   "render: takeover eglCreateWindowSurface failed (0x%x)", eglGetError());
      return -1;
    }
    if (!eglMakeCurrent(r->dpy, r->surf, r->surf, r->ctx)) {
      OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG,
                   "render: takeover eglMakeCurrent failed (0x%x)", eglGetError());
      return -1;
    }
    r->gl_thread = pthread_self();
  }

  /* The three planes, stride-honoured (the decoder's strides are its own; UNPACK_ROW_LENGTH is
   * the ES2 extension the emulator's ES 3.2 context answers).  Each plane's texture lives on the
   * unit its sampler points at — the first run bound all three on the default unit 0 and the
   * shader sampled two empty units, which is why the picture came out green (chroma reading 0). */
  p_glActiveTexture(GL_TEXTURE0);
  p_glBindTexture(GL_TEXTURE_2D, r->tex[0]);
  p_glPixelStorei(GL_UNPACK_ROW_LENGTH, ystride);
  p_glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, w, h, 0, GL_RED, GL_UNSIGNED_BYTE, y);
  p_glActiveTexture(GL_TEXTURE1);
  p_glBindTexture(GL_TEXTURE_2D, r->tex[1]);
  p_glPixelStorei(GL_UNPACK_ROW_LENGTH, ustride);
  p_glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, w / 2, h / 2, 0, GL_RED, GL_UNSIGNED_BYTE, u);
  p_glActiveTexture(GL_TEXTURE2);
  p_glBindTexture(GL_TEXTURE_2D, r->tex[2]);
  p_glPixelStorei(GL_UNPACK_ROW_LENGTH, vstride);
  p_glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, w / 2, h / 2, 0, GL_RED, GL_UNSIGNED_BYTE, v);
  p_glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
  p_glActiveTexture(GL_TEXTURE0);

  /* The three modes as a per-axis scale on the centered quad (the quad maps the frame onto the
   * whole window, so scale < 1 shrinks it into bars and scale > 1 grows it past the edges).
   * With r = frame_aspect/win_aspect: letterbox = (min(1,r), min(1,1/r)) — shrink the axis that
   * would overflow, bars from the clear; crop-fill = (max(1,r), max(1,1/r)) — grow the axis that
   * would leave a gap, cropping the overflow; stretch = (1,1).  Worked example, window 2:1,
   * frame 4:3: letterbox (0.667, 1) pillarboxed, crop-fill (1, 1.5) top/bottom cropped. */
  win_aspect = (double)win_w / (double)win_h;
  frame_aspect = (double)w / (double)h;
  {
    double ar = frame_aspect / win_aspect;   /* not r — that is the renderer, and -Wshadow means it */
    switch (mode) {
      case RENDER_MODE_STRETCH:
        sx = 1.0; sy = 1.0;
        break;
      case RENDER_MODE_CROPFILL:
        sx = ar > 1.0 ? ar : 1.0;
        sy = (1.0 / ar) > 1.0 ? 1.0 / ar : 1.0;
        break;
      default:   /* letterbox */
        sx = ar < 1.0 ? ar : 1.0;
        sy = (1.0 / ar) < 1.0 ? 1.0 / ar : 1.0;
        break;
    }
    p_glUniform2f(r->u_scale, (float)sx, (float)sy);
  }

  p_glViewport(0, 0, (GLsizei)win_w, (GLsizei)win_h);
  p_glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
  p_glClear(GL_COLOR_BUFFER_BIT);
  p_glEnableVertexAttribArray((GLuint)r->a_pos);
  p_glEnableVertexAttribArray((GLuint)r->a_tex);
  p_glVertexAttribPointer((GLuint)r->a_pos, 2, GL_FLOAT, GL_FALSE, 16, QUAD);
  p_glVertexAttribPointer((GLuint)r->a_tex, 2, GL_FLOAT, GL_FALSE, 16, QUAD + 2);
  p_glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
  {
    /* The verification window's truth-teller: what the draw actually used, every 50th frame.
       Measured 2026-10-23: the picture froze at ~2 s in every session and mode switches did not
       reach the screen — this line is what separates "the draw never ran" from "the draw ran and
       the compositor did not show it". */
    static unsigned long draw_n;
    int swapped;
    draw_n++;
    /* Task 5.5: the shot hook — the back buffer now holds the frame just drawn (the frame
     * about to be displayed); a pending shot answers HERE, before the swap rotates it.  The
     * gl thread runs the hook with the context current — the readback's own rule.  Measured
     * 2026-11-02: answering before the FIRST draw cannot work — the loop can park paused
     * before frame 0, and there is no context yet; the answer must live on the draw itself. */
    if (r->shot_hook)
      r->shot_hook(r, r->shot_hook_arg);
    swapped = eglSwapBuffers(r->dpy, r->surf);
    if (draw_n <= 5 || draw_n % 50 == 0)
      OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG,
                   "render draw #%{public}lu mode %{public}d scale %{public}f x %{public}f swap %{public}d",
                   draw_n, mode, sx, sy, swapped);
    if (!swapped) {
      OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "render: eglSwapBuffers failed (0x%x)",
                   eglGetError());
      return -1;
    }
  }
  return 0;
}

/* Task 5.5 (spec render-pipeline 截图).  Call on the gl thread with the context current —
 * the loop thread answers this from the shot_req the NAPI side set (the request pattern,
 * playback.h's thread rules).  The back buffer right after the draw IS the frame about to
 * be displayed; reading it before the swap is the clean readback (renderprobe proved the
 * proc-address path rasterizes for real on this emulator — the green pixel).  Rows come out
 * bottom-up (GL convention); the caller gets them as-read, flip is the UI layer's. */
int renderer_readback(struct renderer *r, unsigned char **out, unsigned int *w,
                      unsigned int *h, char *err, size_t errlen) {
  unsigned char *px;

  err[0] = '\0';
  if (!r || !r->gl_ready || r->surf == EGL_NO_SURFACE) {
    snprintf(err, errlen, "readback: no window/context (the shot needs a live render path)");
    return -1;
  }
  px = malloc((size_t)r->win_w * r->win_h * 4);
  if (!px) {
    snprintf(err, errlen, "readback: out of memory");
    return -1;
  }
  /* The gl thread owns the context — the window surface's queue is bound to the thread that
   * created it (the takeover note above: after the creating thread exits, swaps fail on any
   * other), so the readback runs there, through the request pattern.  The JS thread cannot
   * borrow while the loop is parked (measured 2026-11-02: the borrow's makeCurrent answers
   * but the read answers nothing useful) — the verb is async and the loop answers when it
   * wakes. */
  int borrowed = 0;
  if (pthread_equal(r->gl_thread, pthread_self()) == 0) {
    free(px);
    snprintf(err, errlen, "readback: not the gl thread (the request pattern answers)");
    return -1;
  }
  p_glReadPixels(0, 0, (GLsizei)r->win_w, (GLsizei)r->win_h, GL_RGBA, GL_UNSIGNED_BYTE, px);
  if (p_glGetError()) {
    free(px);
    if (borrowed)
      eglMakeCurrent(r->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    snprintf(err, errlen, "readback: glReadPixels answered an error");
    return -1;
  }
  if (borrowed)
    eglMakeCurrent(r->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  *out = px;
  *w = r->win_w;
  *h = r->win_h;
  return 0;
}

void renderer_destroy(struct renderer *r) {
  if (!r)
    return;
  /* The gl thread is joined before this runs (playback owns the order); the EGL teardown
   * belongs to the thread that made the context current, so it happens there — this is the
   * bookkeeping after that. */
  pthread_mutex_destroy(&r->m);
  free(r);
}

/* Task 4.1: the EGL teardown, run by the thread that made the context current (the loop
 * thread, on its exit) — the per-instance EGL is what the recycle leaked: eglGetDisplay/
 * Initialize/CreateContext/CreateWindowSurface each hold driver fds (the emulator's GPU
 * passthrough measured ~20 per instance via the 10-cycle fd counter, 2026-10-31).  The
 * renderer_destroy comment has always said the teardown belongs here; this is the code. */
void renderer_release_egl(struct renderer *r) {
  if (!r || r->dpy == EGL_NO_DISPLAY)
    return;
  eglMakeCurrent(r->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  if (r->surf != EGL_NO_SURFACE) { eglDestroySurface(r->dpy, r->surf); r->surf = EGL_NO_SURFACE; }
  if (r->ctx != EGL_NO_CONTEXT) { eglDestroyContext(r->dpy, r->ctx); r->ctx = EGL_NO_CONTEXT; }
  eglTerminate(r->dpy);
  r->dpy = EGL_NO_DISPLAY;
}
