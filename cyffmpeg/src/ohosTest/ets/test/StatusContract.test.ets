/*
 * fix-4k-hevc-playback 2.2 — the public status contract for the frame counters (D2):
 *   1. kernel B, legacy route (handle 0): frames_drawn grows while playing, and the public
 *      status() agrees EXACTLY with native playbackStatus()/statusH(0) once paused (the
 *      counters freeze, so the comparison is not a race).
 *   2. kernel B, per-instance route (handle != 0): the same growth + agreement via statusH(h).
 *      The handle is allocated the way bind() does it (native.createInstance) but without a
 *      surface — headless prepare/play is the legal test shape (playback.h), and this keeps
 *      the contract test off the XComponent path.
 *   3. kernel A answers -1 for both counters (the "not supported" contract) and its three
 *      time fields keep their shapes.
 * "Playing" alone is no longer evidence — this is the assertion that turns the performance
 * probe's false-green into a real check.
 */
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import native from 'libcyffmpeg.so';
import { FfmpegKernel } from '../../../../Index';
import { AVPlayerCore, PlayerState, PlaybackStatus } from '@cy/harmonyos-player';

const DOMAIN = 0xC123;
const TAG = 'cyplayer';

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

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

export default function statusContractTest() {
  describe('StatusContract', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/statuscontract';
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }
      goldenPath = stage('golden.mp4');   /* 8 s — plenty for the 1.5 s sampling window */
    })

    it('kernel_b_legacy_route_counters_grow_and_agree', 0, async () => {
      const k: FfmpegKernel = new FfmpegKernel();
      expect(k.prepare(goldenPath)).assertTrue();
      expect(k.play()).assertTrue();
      await settle(800);
      const s1: PlaybackStatus = k.status();
      await settle(700);
      const s2: PlaybackStatus = k.status();
      hilog.info(DOMAIN, TAG,
        'StatusContract legacy: drawn %{public}d -> %{public}d, dropped %{public}d -> %{public}d',
        s1.frames_drawn ?? -99, s2.frames_drawn ?? -99, s1.frames_dropped ?? -99, s2.frames_dropped ?? -99);
      expect((s2.frames_drawn ?? -1) > (s1.frames_drawn ?? -1)).assertTrue();
      /* the time fields keep their contract while the counters ride along */
      expect(s2.duration_us > 0).assertTrue();
      expect(s2.position_us >= 0).assertTrue();
      /* freeze the counters, then the agreement is exact, not a race */
      k.pause();
      await settle(150);
      const pub: PlaybackStatus = k.status();
      const rawLegacy = native.playbackStatus();
      const rawH = native.statusH(0);
      expect(pub.frames_drawn ?? -1).assertEqual(rawLegacy.frames_drawn);
      expect(pub.frames_dropped ?? -1).assertEqual(rawLegacy.frames_dropped);
      expect(pub.frames_drawn ?? -1).assertEqual(rawH.frames_drawn);
      expect(pub.frames_dropped ?? -1).assertEqual(rawH.frames_dropped);
      k.stop();
      k.reset();
      expect(k.getState()).assertEqual(PlayerState.Idle);
    })

    it('kernel_b_instance_route_counters_grow_and_agree', 0, async () => {
      const k: FfmpegKernel = new FfmpegKernel();
      /* the per-instance route without a surface: allocate the handle the way bind() does,
       * then prepare/play route through the _h verbs (headless is the legal test shape). */
      k.handle = native.createInstance();
      expect(k.handle > 0).assertTrue();
      expect(k.prepare(goldenPath)).assertTrue();
      expect(k.play()).assertTrue();
      await settle(800);
      const s1: PlaybackStatus = k.status();
      await settle(700);
      const s2: PlaybackStatus = k.status();
      hilog.info(DOMAIN, TAG,
        'StatusContract instance %{public}d: drawn %{public}d -> %{public}d',
        k.handle, s1.frames_drawn ?? -99, s2.frames_drawn ?? -99);
      expect((s2.frames_drawn ?? -1) > (s1.frames_drawn ?? -1)).assertTrue();
      k.pause();
      await settle(150);
      const pub: PlaybackStatus = k.status();
      const rawH = native.statusH(k.handle);
      expect(pub.frames_drawn ?? -1).assertEqual(rawH.frames_drawn);
      expect(pub.frames_dropped ?? -1).assertEqual(rawH.frames_dropped);
      const h = k.handle;
      k.stop();
      native.destroyInstance(h);
      k.handle = 0;
      k.reset();
    })

    it('kernel_a_answers_minus_one_and_keeps_time_fields', 0, () => {
      const a: AVPlayerCore = new AVPlayerCore();
      /* no cross-interface annotation: AVPlayerCore.status() answers PlayerKernel.ets's
       * PlaybackStatus, not the Index.ets mirror — ArkTS forbids structural assignment. */
      const s = a.status();
      expect(s.frames_drawn ?? 0).assertEqual(-1);
      expect(s.frames_dropped ?? 0).assertEqual(-1);
      /* the three time fields keep their shapes (numbers; -1 = not reported) */
      expect(typeof s.position_us).assertEqual('number');
      expect(typeof s.buffered_us).assertEqual('number');
      expect(typeof s.duration_us).assertEqual('number');
    })
  })
}