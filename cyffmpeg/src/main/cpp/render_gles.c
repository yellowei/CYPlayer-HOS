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
/* GLES3 sized two-channel format — the NV12/NV21 interleaved chroma plane (U,V or V,U as the
 * R,G texels of one w/2 x h/2 texture).  Same fallback rule as the enums above. */
#ifndef GL_RG
#define GL_RG 0x8227
#endif
#ifndef GL_RG8
#define GL_RG8 0x822B
#endif
#ifndef GL_UNPACK_ROW_LENGTH
/* Task 6.2 (the DEL-AL20): this was 0x00CF — not a valid glPixelStorei pname on the real
 * driver (GL_INVALID_ENUM every upload; the emulator's passthrough accepted the bogus
 * value silently, so the picture looked fine there and was garbage here).  The registry
 * value is 0x0CF2. */
#define GL_UNPACK_ROW_LENGTH 0x0CF2
#endif
/* Task 6.2 (the DEL-AL20): the draw path uses the three enums above — ES3-era — but the
 * context was created as ES2.  The emulator's passthrough handed out an ES 3.2 context
 * regardless and never checked; the real driver enforces the context's version and answered
 * GL_INVALID_ENUM (the two-path direct check disagreed on 87.6% of pixels — the GL picture
 * was garbage).  The context version is ABI-conditional below. */
#ifndef EGL_OPENGL_ES3_BIT_KHR
#define EGL_OPENGL_ES3_BIT_KHR 0x0040
#endif
/* The context version is ABI-conditional (the Sonic precedent): the emulator's passthrough
 * hands out ES3.2 regardless and ES3-versioned contexts are heavier — the list stage's 2-3
 * players drown its ~1-2 ceiling (the 4.4 measurement) within seconds, which is where the
 * suite died after the blanket ES3 switch.  x86_64 keeps the ES2-versioned context the
 * emulator baseline was measured on; arm64 gets the real ES3 the enums need.  The VBO and
 * the uniform matrix are ES2-core and serve both. */
#if defined(__x86_64__)
#define CY_RT_BIT EGL_OPENGL_ES2_BIT
#define CY_CTX_VERSION 2
#else
#define CY_RT_BIT EGL_OPENGL_ES3_BIT_KHR
#define CY_CTX_VERSION 3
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
typedef void   (*fn_glUniform1f)(GLint, GLfloat);
typedef void   (*fn_glUniform2f)(GLint, GLfloat, GLfloat);
typedef void   (*fn_glUniform4f)(GLint, GLfloat, GLfloat, GLfloat, GLfloat);  /* task 6.2: the matrix */
typedef void   (*fn_glDrawArrays)(GLenum, GLint, GLsizei);
typedef void   (*fn_glClearColor)(GLfloat, GLfloat, GLfloat, GLfloat);
typedef void   (*fn_glClear)(GLenum);
typedef void   (*fn_glViewport)(GLint, GLint, GLsizei, GLsizei);
typedef const unsigned char *(*fn_glGetString)(GLenum);
typedef void   (*fn_glGetShaderiv)(GLuint, GLenum, GLint *);
typedef void   (*fn_glGetProgramiv)(GLuint, GLenum, GLint *);
typedef void   (*fn_glReadPixels)(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void *);
typedef GLenum (*fn_glGetError)(void);   /* task 5.5: the readback's error check */
/* Task 6.2 (the DEL-AL20): the quad goes up as a buffer object — ES3 removed client-side
 * vertex arrays, and the real driver answers a client pointer with an error (the emulator's
 * passthrough accepted it).  These three are ES2 core, so both worlds are served. */
typedef void   (*fn_glGenBuffers)(GLsizei, GLuint *);
typedef void   (*fn_glBindBuffer)(GLenum, GLuint);
typedef void   (*fn_glBufferData)(GLenum, GLsizeiptr, const void *, GLenum);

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
static fn_glUniform1f            p_glUniform1f;   /* the V-flip switch */
static fn_glUniform2f            p_glUniform2f;
static fn_glUniform4f            p_glUniform4f;   /* task 6.2: the YUV→RGB matrix rows */
static fn_glDrawArrays           p_glDrawArrays;
static fn_glClearColor           p_glClearColor;
static fn_glClear                p_glClear;
static fn_glViewport             p_glViewport;
static fn_glGetString            p_glGetString;
static fn_glGetShaderiv          p_glGetShaderiv;
static fn_glGetProgramiv         p_glGetProgramiv;
static fn_glReadPixels           p_glReadPixels;   /* task 5.5's screenshot readback */
static fn_glGetError             p_glGetError;     /* task 5.5: the readback's error check */
static fn_glGenBuffers           p_glGenBuffers;   /* task 6.2: the quad's VBO */
static fn_glBindBuffer           p_glBindBuffer;
static fn_glBufferData           p_glBufferData;

#define FETCH(n) do { *(void **)&p_##n = eglGetProcAddress(#n); if (!p_##n) { \
    snprintf(err, errlen, "eglGetProcAddress(%s) answered NULL", #n); return -1; } } while (0)

/* u_vflip: 0 = the quad as authored (tex v=0 lands on gl y=-1, the GL bottom) — the shape the
 * DEL-AL20 accepts as upright, because its stack answers readbacks top-down (Screenshot.test's
 * 2026-11-02 diag); 1 = the same quad with V mirrored, for stacks with textbook GL semantics
 * (the emulator's passthrough), where the authored mapping lands the picture upside down —
 * measured 2026-12-02: the gradient strip sat at rows 28..60 of a 320x240 crop, the reference
 * has it at 180..211.  See playback_set_render_flip (render_gles.h). */
static const char *VS =
  "attribute vec2 a_pos;\n"
  "attribute vec2 a_tex;\n"
  "uniform vec2 u_scale;\n"
  "uniform float u_vflip;\n"
  "varying vec2 v_tex;\n"
  "void main() {\n"
  "  gl_Position = vec4(a_pos * u_scale, 0.0, 1.0);\n"
  "  v_tex = vec2(a_tex.x, mix(a_tex.y, 1.0 - a_tex.y, u_vflip));\n"
  "}\n";

/* The YUV→RGB matrix rides in as three vec4 rows (kY, kCb, kCr, bias) on raw 0-255 inputs —
 * task 6.2 (the DEL-AL20): the matrix follows the frame's tags the way swscale's does; the
 * hardcoded BT.601 math was right for the goldens' encoder path but the device run proved the
 * two paths must agree per-frame, not per-hardcode.  The emulator rasterizes for real, so the
 * picture that comes out is the picture the demo shows; the screenshot verification compares
 * against the reference tool's own extracted frames. */
static const char *FS =
  "precision mediump float;\n"
  "varying vec2 v_tex;\n"
  "uniform sampler2D u_y;\n"
  "uniform sampler2D u_u;\n"
  "uniform sampler2D u_v;\n"
  "uniform sampler2D u_uv;\n"   /* NV12/NV21: interleaved chroma plane (R=U/V, G=V/U) */
  "uniform float u_nv12;\n"     /* 0 = planar YUV420P, 1 = NV12, 2 = NV21 */
  "uniform vec4 u_r;\n"
  "uniform vec4 u_g;\n"
  "uniform vec4 u_b;\n"
  "void main() {\n"
  "  float y = texture2D(u_y, v_tex).r * 255.0;\n"
  "  vec2 pl = vec2(texture2D(u_u, v_tex).r, texture2D(u_v, v_tex).r) * 255.0;\n"
  "  vec2 nv = texture2D(u_uv, v_tex).rg * 255.0;\n"
  "  float cb = mix(pl.x, nv.x, step(0.5, u_nv12));\n"
  "  float cr = mix(pl.y, nv.y, step(0.5, u_nv12));\n"
  "  float sw = step(1.5, u_nv12);\n"   /* NV21: the bytes are V,U — swap the two channels */
  "  float cb2 = mix(cb, cr, sw);\n"
  "  float cr2 = mix(cr, cb, sw);\n"
  "  cb = cb2;\n"
  "  cr = cr2;\n"
  "  float r = u_r.x * y + u_r.y * cb + u_r.z * cr + u_r.w;\n"
  "  float g = u_g.x * y + u_g.y * cb + u_g.z * cr + u_g.w;\n"
  "  float b = u_b.x * y + u_b.y * cb + u_b.z * cr + u_b.w;\n"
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
  int flip_y;                      /* 1 = mirror V (render_gles.h: renderer_set_flip) */
  GLuint prog;
  GLuint vbo;                      /* task 6.2: the quad as a buffer object (ES3 has no client arrays) */
  GLint a_pos, a_tex, u_scale, u_y, u_u, u_v, u_uv, u_nv12, u_vflip;
  GLint u_r, u_g, u_b;             /* task 6.2: the YUV→RGB matrix rows (kY, kCb, kCr, bias) */
  GLuint tex[3];
  pthread_t gl_thread;             /* the thread the context is current on (the playback thread) */
  pthread_mutex_t m;               /* guards win/attached/mode across threads */
};

/* EGL display clients (task 6.2, the DEL-AL20, 2026-11-02): eglGetDisplay(EGL_DEFAULT_DISPLAY)
 * is process-wide — eglTerminate invalidates EVERY client's context, not just the caller's.
 * The emulator's passthrough tolerated per-instance terminate (the 10-cycle fd clause was
 * measured through it); the real driver died at the second teardown with other clients live
 * (the Screenshot class: the process died at the second instance's release).  So: count the
 * clients; terminate only when the last one releases.  Failed creates are not clients — only
 * a renderer that reaches *out is counted (and is the one that gets released). */
static int g_egl_clients;
static pthread_mutex_t g_egl_clients_m = PTHREAD_MUTEX_INITIALIZER;

/* The V-flip ask, remembered here because the demo asks in aboutToAppear — before the surface's
 * OnSurfaceCreated, so the renderer that will draw does not exist yet.  renderer_set_flip
 * overrides it per instance; renderer_set_default_flip makes later renderers inherit it. */
static int g_default_flip;

void renderer_set_default_flip(int on) { g_default_flip = on ? 1 : 0; }

static const EGLint CY_CFG[] = { EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
                                 EGL_RENDERABLE_TYPE, CY_RT_BIT, EGL_NONE };
static const EGLint CY_CTX[] = { EGL_CONTEXT_CLIENT_VERSION, CY_CTX_VERSION, EGL_NONE };

/* Display + config + context, the part of renderer_create that has to happen again after a
 * release: renderer_release_egl returns the renderer to its pre-create shape (no display,
 * gl_ready 0), and the next draw's gl_init calls this on its own thread.  Split out for that
 * round trip, not for symmetry. */
static int egl_bringup(struct renderer *r, char *err, size_t errlen) {
  EGLint major = 0, minor = 0, n = 0;

  r->dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
  if (r->dpy == EGL_NO_DISPLAY) { snprintf(err, errlen, "eglGetDisplay"); return -1; }
  if (!eglInitialize(r->dpy, &major, &minor)) {
    snprintf(err, errlen, "eglInitialize"); r->dpy = EGL_NO_DISPLAY; return -1;
  }
  if (!eglChooseConfig(r->dpy, CY_CFG, &r->cfg, 1, &n) || n < 1) {
    snprintf(err, errlen, "eglChooseConfig (window-capable)");
    eglTerminate(r->dpy); r->dpy = EGL_NO_DISPLAY; return -1;
  }
  r->ctx = eglCreateContext(r->dpy, r->cfg, EGL_NO_CONTEXT, CY_CTX);
  if (r->ctx == EGL_NO_CONTEXT) {
    snprintf(err, errlen, "eglCreateContext");
    eglTerminate(r->dpy); r->dpy = EGL_NO_DISPLAY; return -1;
  }
  pthread_mutex_lock(&g_egl_clients_m);
  g_egl_clients++;                 /* this renderer owns an initialize on the shared display */
  pthread_mutex_unlock(&g_egl_clients_m);
  return 0;
}

int renderer_create(struct renderer **out, char *err, size_t errlen) {
  struct renderer *r = calloc(1, sizeof *r);

  err[0] = '\0';
  if (!r) { snprintf(err, errlen, "out of memory"); return -1; }
  r->flip_y = g_default_flip;
  pthread_mutex_init(&r->m, NULL);

  /* EGL linked normally — the runtime lib is real (the probe walked it).  Config chosen for
   * WINDOW_BIT because this layer draws to a window; the probe's pbuffer path proved the stack
   * rasterizes, the window path is what the demo runs. */
  r->dpy = EGL_NO_DISPLAY;
  if (egl_bringup(r, err, errlen) != 0) { pthread_mutex_destroy(&r->m); free(r); return -1; }

  /* The GL entry points — the measured rule, fetched once while no context is needed yet. */
  FETCH(glGenTextures); FETCH(glActiveTexture); FETCH(glBindTexture); FETCH(glTexImage2D); FETCH(glTexParameteri);
  FETCH(glPixelStorei); FETCH(glCreateShader); FETCH(glShaderSource); FETCH(glCompileShader);
  FETCH(glCreateProgram); FETCH(glAttachShader); FETCH(glLinkProgram); FETCH(glUseProgram);
  FETCH(glGetAttribLocation); FETCH(glGetUniformLocation); FETCH(glEnableVertexAttribArray);
  FETCH(glVertexAttribPointer); FETCH(glUniform1i); FETCH(glUniform1f); FETCH(glUniform2f); FETCH(glUniform4f); FETCH(glDrawArrays);
  FETCH(glClearColor); FETCH(glClear); FETCH(glViewport); FETCH(glGetString);
  FETCH(glGetShaderiv); FETCH(glGetProgramiv); FETCH(glReadPixels); FETCH(glGetError);
  FETCH(glGenBuffers); FETCH(glBindBuffer); FETCH(glBufferData);   /* task 6.2: the quad's VBO */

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

/* The V-flip switch (render_gles.h).  Same shape as the mode: set from the JS thread before or
 * between draws, read under the lock at draw time. */
void renderer_set_flip(struct renderer *r, int on) {
  pthread_mutex_lock(&r->m);
  r->flip_y = on ? 1 : 0;
  pthread_mutex_unlock(&r->m);
}

/* Surface resize (render_gles.h): same locking shape as the mode/flip setters — written from
 * the UI thread between draws, read under the lock at draw time.  The EGL window surface reads
 * its buffers' geometry from the native window (the framework resized it); the viewport and
 * the aspect math needed the new size, which only attach had set until now. */
void renderer_set_size(struct renderer *r, unsigned int w, unsigned int h) {
  pthread_mutex_lock(&r->m);
  if (w > 0 && h > 0) {
    r->win_w = w;
    r->win_h = h;
  }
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
  /* A renderer that went through renderer_release_egl has no display (stop owns the teardown —
   * every playback gets its own EGL session, see the release comment).  Bring it back here, on
   * the thread that will draw, so the surface is created by its owner and its buffers reach
   * the compositor (the second-play black screen was a surface rebuilt on a stranger thread). */
  if (r->dpy == EGL_NO_DISPLAY) {
    if (egl_bringup(r, err, errlen) != 0)
      return -1;
  }
  /* Real drivers match the window's buffer format to the config's native visual — the
   * emulator's passthrough never checked (EGL_BAD_MATCH 0x3009 on the DEL-AL20, task 6.2,
   * 2026-11-02).  The OHOS recipe: read the window's format, choose a config whose
   * NATIVE_VISUAL_ID matches it, and rebuild the context on that config if the create-time
   * pick differs (the window is only known here — create ran before attach). */
  {
    int winFmt = 0;
    if (OH_NativeWindow_NativeWindowHandleOpt(r->win, GET_FORMAT, &winFmt) == 0 && winFmt != 0) {
      EGLint attrs[] = { EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
                         EGL_RENDERABLE_TYPE, CY_RT_BIT,
                         EGL_NATIVE_VISUAL_ID, winFmt, EGL_NONE };
      EGLint n2 = 0;
      EGLConfig cfg2;
      if (eglChooseConfig(r->dpy, attrs, &cfg2, 1, &n2) && n2 >= 1 && cfg2 != r->cfg) {
        EGLint ctx2[] = { EGL_CONTEXT_CLIENT_VERSION, CY_CTX_VERSION, EGL_NONE };
        r->cfg = cfg2;
        eglDestroyContext(r->dpy, r->ctx);
        r->ctx = eglCreateContext(r->dpy, r->cfg, EGL_NO_CONTEXT, ctx2);
        if (r->ctx == EGL_NO_CONTEXT) { snprintf(err, errlen, "eglCreateContext (visual-matched)"); return -1; }
      }
    }
    /* The other direction of the same handshake (the OHOS sample's recipe): when the window
     * carries no format yet (GET_FORMAT answers 0 — the framework sets it later), set the
     * config's native visual ONTO the window before the surface is born.  0x3009 said the
     * real driver checks this; the emulator's passthrough never did. */
    {
      EGLint visual = 0;
      if (eglGetConfigAttrib(r->dpy, r->cfg, EGL_NATIVE_VISUAL_ID, &visual) && visual)
        OH_NativeWindow_NativeWindowHandleOpt(r->win, SET_FORMAT, visual);
    }
  }
  r->surf = eglCreateWindowSurface(r->dpy, r->cfg, (EGLNativeWindowType)r->win, NULL);
  if (r->surf == EGL_NO_SURFACE) {
    /* The error code is the diagnosis on real drivers (the emulator's passthrough never
     * taught us this — task 6.2, the DEL-AL20 run 2026-11-02). */
    snprintf(err, errlen, "eglCreateWindowSurface (0x%x)", eglGetError());
    return -1;
  }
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
  r->u_vflip = p_glGetUniformLocation(r->prog, "u_vflip");
  r->u_y = p_glGetUniformLocation(r->prog, "u_y");
  r->u_u = p_glGetUniformLocation(r->prog, "u_u");
  r->u_v = p_glGetUniformLocation(r->prog, "u_v");
  r->u_uv = p_glGetUniformLocation(r->prog, "u_uv");
  r->u_nv12 = p_glGetUniformLocation(r->prog, "u_nv12");
  r->u_r = p_glGetUniformLocation(r->prog, "u_r");   /* task 6.2: the matrix rows */
  r->u_g = p_glGetUniformLocation(r->prog, "u_g");
  r->u_b = p_glGetUniformLocation(r->prog, "u_b");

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
  p_glUniform1i(r->u_uv, 1);   /* the NV12 chroma plane rides on texture unit 1 (tex[1]) */

  /* Task 6.2 (the DEL-AL20): the quad lives in a buffer object, uploaded here on the gl
   * thread (the context is current).  ES3 removed client-side vertex arrays — the real
   * driver rejected the client pointer and drew nothing (black readback); the emulator's
   * passthrough had always accepted it.  Buffer objects are ES2 core, so both worlds work. */
  p_glGenBuffers(1, &r->vbo);
  p_glBindBuffer(GL_ARRAY_BUFFER, r->vbo);
  p_glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(4 * 4 * sizeof(GLfloat)), QUAD, GL_STATIC_DRAW);

  OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, "render gl_init: gl '%{public}s'",
               (const char *)p_glGetString(GL_VERSION));
  r->gl_ready = 1;
  return 0;
}

/* The shared draw.  chroma_fmt: 0 = planar YUV420P (u=U, v=V), 1 = NV12 (u=interleaved UV,
 * ustride is the chroma row stride in bytes), 2 = NV21 (u=interleaved VU). */
static int draw_impl(struct renderer *r, const unsigned char *y, int ystride,
                     const unsigned char *u, int ustride, const unsigned char *v, int vstride,
                     int chroma_fmt, int w, int h, int colorspace, int range) {
  char err[128];
  double win_aspect, frame_aspect;
  double sx, sy;                   /* the mode's per-axis scale — hoisted for the draw log */
  unsigned int win_w, win_h;
  int mode;
  int flip;

  pthread_mutex_lock(&r->m);
  if (!r->attached || !r->win) { pthread_mutex_unlock(&r->m); return -1; }
  win_w = r->win_w; win_h = r->win_h; mode = r->mode; flip = r->flip_y;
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
    /* A new playback thread took the renderer over.  Measured 2026-10-23: after the creating
     * thread exits, makeCurrent on another thread succeeds but every swap fails.  Measured
     * 2026-12-02 (second play = black screen): rebuilding the surface on the new thread makes
     * swap answer 1 again, but the new surface's buffers never reach the compositor — the
     * picture stays black.  So takeover-without-teardown cannot be made to work on this stack;
     * stop releases the EGL session instead (playback.c) and the next play's gl_init runs the
     * full bring-up on its own thread.  This branch stays as the last-ditch path for renderers
     * whose lifetime did not go through stop_core. */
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
  if (chroma_fmt) {
    /* NV12/NV21: one w/2 x h/2 RG8 texture; UNPACK_ROW_LENGTH counts texels = stride / 2. */
    p_glActiveTexture(GL_TEXTURE1);
    p_glBindTexture(GL_TEXTURE_2D, r->tex[1]);
    p_glPixelStorei(GL_UNPACK_ROW_LENGTH, ustride / 2);
    p_glTexImage2D(GL_TEXTURE_2D, 0, GL_RG8, w / 2, h / 2, 0, GL_RG, GL_UNSIGNED_BYTE, u);
  } else {
    p_glActiveTexture(GL_TEXTURE1);
    p_glBindTexture(GL_TEXTURE_2D, r->tex[1]);
    p_glPixelStorei(GL_UNPACK_ROW_LENGTH, ustride);
    p_glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, w / 2, h / 2, 0, GL_RED, GL_UNSIGNED_BYTE, u);
    p_glActiveTexture(GL_TEXTURE2);
    p_glBindTexture(GL_TEXTURE_2D, r->tex[2]);
    p_glPixelStorei(GL_UNPACK_ROW_LENGTH, vstride);
    p_glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, w / 2, h / 2, 0, GL_RED, GL_UNSIGNED_BYTE, v);
  }
  p_glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
  p_glActiveTexture(GL_TEXTURE0);
  p_glUniform1f(r->u_nv12, chroma_fmt == 2 ? 2.0f : (chroma_fmt ? 1.0f : 0.0f));
  {   /* task 6.2 diag: attribute the real driver's INVALID_ENUM — upload side or draw side */
    GLenum stale = p_glGetError();
    if (stale)
      OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                   "draw: GL error after upload (0x%{public}x)", stale);
  }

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
    p_glUniform1f(r->u_vflip, flip ? 1.0f : 0.0f);
  }

  /* Task 6.2 (the DEL-AL20): the matrix follows the frame's tags (libavutil's values — the
   * header stays libavutil-free), the way swscale's does.  Rows are (kY, kCb, kCr, bias) on
   * raw 0-255 inputs.  UNSPECIFIED: swscale's rule — BT.601 for SD (<720), BT.709 above;
   * limited range unless the frame says full. */
  {
    int bt709, full;
    if (colorspace == 1)                        bt709 = 1;   /* AVCOL_SPC_BT709 */
    else if (colorspace == 5 || colorspace == 6) bt709 = 0;  /* BT601_PAL / BT601_NTSC */
    else                                        bt709 = (h >= 720);   /* UNSPECIFIED */
    full = (range == 2);                        /* AVCOL_RANGE_JPEG; unspecified -> limited */
    static const float M[2][2][3][4] = {
      /* BT.601 limited / full */
      {{{1.1644f, 0, 1.5958f, -222.89f}, {1.1644f, -0.3917f, -0.8129f, 135.56f},
        {1.1644f, 2.0172f, 0, -276.83f}},
       {{1, 0, 1.4020f, -179.46f}, {1, -0.3441f, -0.7141f, 135.47f},
        {1, 1.7720f, 0, -226.82f}}},
      /* BT.709 limited / full */
      {{{1.1644f, 0, 1.7927f, -248.10f}, {1.1644f, -0.2132f, -1.5394f, 205.70f},
        {1.1644f, 2.1124f, 0, -289.02f}},
       {{1, 0, 1.5748f, -201.57f}, {1, -0.1873f, -0.4681f, 83.89f},
        {1, 1.8556f, 0, -237.52f}}}
    };
    const float (*m)[4] = M[bt709][full];
    p_glUniform4f(r->u_r, m[0][0], m[0][1], m[0][2], m[0][3]);
    p_glUniform4f(r->u_g, m[1][0], m[1][1], m[1][2], m[1][3]);
    p_glUniform4f(r->u_b, m[2][0], m[2][1], m[2][2], m[2][3]);
  }

  p_glViewport(0, 0, (GLsizei)win_w, (GLsizei)win_h);
  p_glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
  p_glClear(GL_COLOR_BUFFER_BIT);
  p_glBindBuffer(GL_ARRAY_BUFFER, r->vbo);   /* task 6.2: the quad's buffer object (ES3 rule) */
  p_glEnableVertexAttribArray((GLuint)r->a_pos);
  p_glEnableVertexAttribArray((GLuint)r->a_tex);
  p_glVertexAttribPointer((GLuint)r->a_pos, 2, GL_FLOAT, GL_FALSE, 16, (const void *)(intptr_t)0);
  p_glVertexAttribPointer((GLuint)r->a_tex, 2, GL_FLOAT, GL_FALSE, 16, (const void *)(intptr_t)8);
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
                   "render draw #%{public}lu mode %{public}d win %{public}ux%{public}u frame %{public}dx%{public}d scale %{public}f x %{public}f swap %{public}d hook %{public}d",
                   draw_n, mode, win_w, win_h, w, h, sx, sy, swapped, r->shot_hook ? 1 : 0);
    if (!swapped) {
      OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, "render: eglSwapBuffers failed (0x%x)",
                   eglGetError());
      return -1;
    }
  }
  return 0;
}

int renderer_draw(struct renderer *r, const unsigned char *y, int ystride,
                  const unsigned char *u, int ustride, const unsigned char *v, int vstride,
                  int w, int h, int colorspace, int range) {
  return draw_impl(r, y, ystride, u, ustride, v, vstride, 0, w, h, colorspace, range);
}

int renderer_draw_hw(struct renderer *r, const unsigned char *y, int ystride,
                     const unsigned char *u, const unsigned char *v, int uv_stride,
                     int chroma_fmt, int w, int h, int colorspace, int range) {
  if (chroma_fmt == RENDER_CHROMA_PLANAR)
    return draw_impl(r, y, ystride, u, uv_stride, v, uv_stride, 0, w, h, colorspace, range);
  return draw_impl(r, y, ystride, u, uv_stride, NULL, 0, chroma_fmt == RENDER_CHROMA_NV21 ? 2 : 1,
                   w, h, colorspace, range);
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
  /* Task 6.2 diag (the DEL-AL20, 0x500 INVALID_ENUM): glGetError answers the OLDEST error in
   * the queue — it may belong to the draw path, not to this call.  Drain first: a stale error
   * here means the readback's own data is good and the failure is the draw's enum discipline. */
  {
    GLenum stale;
    while ((stale = p_glGetError()) != 0)
      OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                   "readback: stale GL error before read (0x%{public}x)", stale);
  }
  p_glReadPixels(0, 0, (GLsizei)r->win_w, (GLsizei)r->win_h, GL_RGBA, GL_UNSIGNED_BYTE, px);
  GLenum glerr = p_glGetError();   /* the code, task 6.2 — the emulator's passthrough never
                                      entered this branch, so the code was never written */
  if (glerr) {
    free(px);
    if (borrowed)
      eglMakeCurrent(r->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    snprintf(err, errlen, "readback: glReadPixels answered an error (0x%x)", glerr);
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
  pthread_mutex_lock(&g_egl_clients_m);
  if (--g_egl_clients <= 0)
    eglTerminate(r->dpy);   /* the last client — only now is the shared display ours to kill */
  pthread_mutex_unlock(&g_egl_clients_m);
  r->dpy = EGL_NO_DISPLAY;
  /* Back to the pre-create shape: the GL objects died with the context, so their names must not
   * be reused, and the next draw's gl_init rebuilds surface + program + textures on its own
   * thread.  Without this, the next play took the takeover branch above — swaps answered 1 and
   * the screen stayed black (measured 2026-12-02). */
  r->gl_ready = 0;
  r->prog = 0;
  r->vbo = 0;
  r->tex[0] = r->tex[1] = r->tex[2] = 0;
  r->cfg = (EGLConfig)0;
  memset(&r->gl_thread, 0, sizeof r->gl_thread);
}
