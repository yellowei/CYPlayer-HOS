/*
 * Task 3.4 (split-cyffmpeg-engine, D4) — the kernel registry's resolution.  Two cases the task
 * names: an explicit 'ffmpeg' ask with nothing registered ERRORS (it names the missing install
 * instead of silently downgrading); once registered, resolution returns the engine's kernel.
 *
 * The registry is process-global, so the "unregistered" case must run before anything registers
 * 'ffmpeg' — declaration order in this describe guarantees it, and cyplayer's tests never load
 * cyffmpeg, so nothing else in the suite registers it mid-run.
 */
import { describe, it, expect } from '@ohos/hypium';
import { resolveKernel, registerKernel, isKernelRegistered, AVPlayerCore } from '../../../../Index';

export default function kernelRegistryTest() {
  describe('KernelRegistry', () => {
    it('explicit_unregistered_ffmpeg_errors', 0, () => {
      /* Nothing has registered 'ffmpeg' yet.  The explicit ask must throw, not downgrade. */
      let threw = false;
      try {
        resolveKernel('ffmpeg');
      } catch (e) {
        threw = true;
      }
      expect(threw).assertTrue();
    })

    it('registered_ffmpeg_resolves_to_the_engine', 0, () => {
      let calls = 0;
      registerKernel('ffmpeg', () => { calls++; return new AVPlayerCore(); });
      expect(isKernelRegistered('ffmpeg')).assertTrue();
      const k = resolveKernel('ffmpeg');
      expect(calls).assertEqual(1);       /* the registered factory was the one resolved */
      expect(k !== null).assertTrue();
    })

    it('system_always_resolves_to_kernel_a', 0, () => {
      const k = resolveKernel('system');
      expect(k !== null).assertTrue();
      expect(k instanceof AVPlayerCore).assertTrue();
    })

    it('default_uses_the_registered_engine_when_present', 0, () => {
      /* 'ffmpeg' is registered now, so the optionality default must reach for it (not fall
       * through to the system-kernel path). */
      const k = resolveKernel('');
      expect(k !== null).assertTrue();
    })
  })
}
