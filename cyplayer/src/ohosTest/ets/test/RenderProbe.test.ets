/*
 * Task 2.4's spike test — the question is in renderprobe.h's header comment: can THIS device run
 * the EGL/GLES path D4 commits to?  The test runs the dlopen-first chain and logs every step; the
 * log is the deliverable, and the assertion is only that the probe ran at all (a hang or a crash
 * here is also an answer, just a louder one).
 *
 * What the answer decides: if the chain walks to a green pixel on the emulator, the render layer
 * can be built and verified HERE, like the decode layer was.  If it stops early — a library that
 * will not load, a context that will not come up, a readback that comes back black — then the
 * emulator is ladder-only for rendering too, the render layer must not link what the emulator
 * cannot load, and 2.4's picture verification waits for a real device (or the Mac).
 *
 * No staging, no context: renderProbe takes no arguments and reads no files.  Same rule as the
 * hwProbe test — the fewer things between the question and the answer.
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, it, expect } from '@ohos/hypium';
import { renderProbe, RenderProbeResult } from '../../../../Internal';

export default function renderProbeTest() {
  describe('RenderProbe', () => {
    it('the_egl_chain_runs_on_this_device', 0, () => {
      const r: RenderProbeResult = renderProbe();
      hilog.info(0xC123, 'cyplayer',
        'renderprobe: dlopen egl=%{public}d gles2=%{public}d nw=%{public}d',
        r.dlopen_egl, r.dlopen_gles2, r.dlopen_nativewindow);
      hilog.info(0xC123, 'cyplayer',
        'renderprobe: init=%{public}d (%{public}d.%{public}d) cfg=%{public}d pbuf=%{public}d ctx=%{public}d',
        r.egl_initialize, r.egl_major, r.egl_minor, r.choose_config, r.pbuffer, r.context);
      hilog.info(0xC123, 'cyplayer',
        'renderprobe: gl "%{public}s" vendor "%{public}s" renderer "%{public}s"',
        r.gl_version, r.gl_vendor, r.gl_renderer);
      hilog.info(0xC123, 'cyplayer',
        'renderprobe: readback=%{public}d err_after_clear=%{public}d viewport=%{public}s',
        r.clear_readback_ok, r.gl_error_after_clear, r.viewport_str);
      hilog.info(0xC123, 'cyplayer', 'renderprobe: note=%{public}s', r.note);
      /* The facts, pinned as measured 2026-10-23: the emulator runs the whole chain — dlopen x3,
       * initialize 1.5, chooseConfig, pbuffer, context, and a clear that RASTERIZES (the center
       * pixel comes back green).  The renderer string says Mali-G77 on a 4.6.0 NVIDIA host driver
       * — the emulator's GPU stack is real, not a stub.  One rule came out of the first run and
       * it is load-bearing: GL entry points must come from eglGetProcAddress.  The ones dlsym'd
       * from libGLESv2 answer calls and rasterize nothing (glGetString NULL, readback black);
       * the proc-address path is the canonical one for ES2 and the only one that works here.
       * libnative_window loads and its CreateNativeWindowFromSurfaceId symbol is present — the
       * surfaceId -> EGL window bridge the render layer needs can link. */
      expect(r.dlopen_egl).assertEqual(1);
      expect(r.dlopen_gles2).assertEqual(1);
      expect(r.dlopen_nativewindow).assertEqual(1);
      expect(r.egl_initialize).assertEqual(1);
      expect(r.context).assertEqual(1);
      expect(r.clear_readback_ok).assertEqual(1);
      expect(r.gl_error_after_clear).assertEqual(0);
      expect(r.viewport_str).assertEqual('0,0,64,64');
      expect(r.gl_version.startsWith('OpenGL ES 3.2')).assertTrue();
      expect(r.note).assertEqual('nativewindow symbol ok');
    })
  })
}
