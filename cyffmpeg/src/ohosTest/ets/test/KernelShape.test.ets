/*
 * Task 3.3 (split-cyffmpeg-engine) — the engine's first ohosTest, two assertions:
 *   1. the SHAPE contract (D13): FfmpegKernel and AVPlayerCore carry the same member set — the
 *      PlayerKernel surface.  Same names, same shapes; the capability subset differs, the member
 *      set does not.  Both `implements PlayerKernel`, so the compiler already checks this; the
 *      test is the runtime double-check (a member that exists in type but not at runtime is the
 *      bug this catches).
 *   2. one prepare/play walk: the engine's native path actually runs (prepare -> Prepared,
 *      play -> Playing, stop, reset -> Idle).  The full behavioral suites land with 4.2.
 */
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { FfmpegKernel } from '../../../../Index';
import { AVPlayerCore, PlayerState, resolveKernel } from '@cy/harmonyos-player';

let ctx: common.Context;
let sandbox: string;
let goldenPath: string;

function stage(name: string): string {
  const data: Uint8Array = ctx.resourceManager.getRawFileContentSync(name);
  const path: string = sandbox + '/' + name;
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  fs.writeSync(file.fd, data.buffer as ArrayBuffer);
  fs.closeSync(file.fd);
  return path;
}

/* The PlayerKernel surface task 3.2 added — the part of the member set most likely to drift.
 * The compiler already checks BOTH kernels against the full PlayerKernel interface (each
 * `implements PlayerKernel`), so the full-set guarantee is compile-time; this runtime check
 * samples the newest additions (a member that exists in type but not at runtime is the bug it
 * catches).  ArkTS has no safe dynamic member access (Record casts and `as unknown` both trip
 * arkts-no-any-unknown), so the sample is written out directly. */
export default function kernelShapeTest() {
  describe('KernelShape', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/shape';
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }
      goldenPath = stage('golden.mp4');
    })

    it('both_kernels_carry_the_full_surface', 0, () => {
      const b: FfmpegKernel = new FfmpegKernel();
      const a: AVPlayerCore = new AVPlayerCore();
      expect(typeof b.capabilities === 'function').assertTrue();
      expect(typeof a.capabilities === 'function').assertTrue();
      expect(typeof b.status === 'function').assertTrue();
      expect(typeof a.status === 'function').assertTrue();
      expect(typeof b.screenshot === 'function').assertTrue();
      expect(typeof a.screenshot === 'function').assertTrue();
      expect(typeof b.selectAudioTrack === 'function').assertTrue();
      expect(typeof a.selectAudioTrack === 'function').assertTrue();
      expect(typeof b.selectSubtitleTrack === 'function').assertTrue();
      expect(typeof a.selectSubtitleTrack === 'function').assertTrue();
      expect(typeof b.setFallbackFrameCallback === 'function').assertTrue();
      expect(typeof a.setFallbackFrameCallback === 'function').assertTrue();
      /* 2026-12-22: the surface-resize verb (fullscreen / rotation) joined the shared set. */
      expect(typeof b.resizeSurface === 'function').assertTrue();
      expect(typeof a.resizeSurface === 'function').assertTrue();
    })

    it('one_prepare_play_walks_the_engine', 0, () => {
      const k: FfmpegKernel = new FfmpegKernel();
      expect(k.prepare(goldenPath)).assertTrue();
      expect(k.getState()).assertEqual(PlayerState.Prepared);
      expect(k.play()).assertTrue();
      expect(k.getState()).assertEqual(PlayerState.Playing);
      k.stop();
      k.reset();
      expect(k.getState()).assertEqual(PlayerState.Idle);
    })

    it('engine_self_registration_makes_default_pick_b', 0, () => {
      /* Loading this test's module imported cyffmpeg's Index → task 3.5's registerKernel ran →
       * the optionality default must now pick kernel B (FfmpegKernel), not fall through to the
       * system kernel.  This is the split's promise made executable: install the engine, and
       * the default resolution upgrades to it. */
      const k = resolveKernel('');
      expect(k instanceof FfmpegKernel).assertTrue();
    })
  })
}
