/*
 * Playback main-path hardware decode contract (fix-4k-hevc-playback, cyhwdecode).
 *
 * The decoder-level tests live in HwDecode.test.ets (decodeStream); this suite covers the
 * playback loop's own path: prepare -> play draws frames through libcyhwdecode (dlopen'd from
 * @cy/harmonyos-hwdecode), keeps doing so across a seek, and leaves ineligible streams (the
 * 4:4:4 golden fixture) on software from the start.
 *
 * Observability: native.isHwDecodeActive(handle) reads the loop's use_hw flag (playback.c's
 * playback_hw_active).  On the emulator the platform decoder is absent, so every stream is
 * software and the tests assert that shape; on a device the two 4:2:0 fixtures must be
 * hardware.  Headless is the legal shape here too: the counters prove the decode path ran,
 * the renderer rides the same draw call when a surface is bound.
 */
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import native from 'libcyffmpeg.so';
import { FfmpegKernel, ScreenshotResult, screenshot, setRenderFlip } from '../../../../Index';
import { recorder, onDevice } from '../shared/InjectionRecorder';

const DOMAIN = 0xC123;
const TAG = 'cyplayer';

let ctx: common.Context;
let sandbox: string;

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

async function waitFor(fn: () => boolean, ms: number): Promise<boolean> {
  const t0 = Date.now();
  while (!fn()) {
    if (Date.now() - t0 > ms)
      return false;
    await settle(200);
  }
  return true;
}

/* Park on the next frame and read the GL framebuffer back (the Screenshot suite's dance:
 * request while parked, resume so the loop's next draw answers, pause again).  Returns null
 * when no GL context was available (the emulator's context ceiling) or the poll timed out. */
async function shotOfNextDraw(p: FfmpegKernel): Promise<ScreenshotResult | null> {
  p.pause();
  await settle(400);
  const shotP = screenshot(p.handle);
  p.resume();
  await settle(400);
  p.pause();
  try {
    return await shotP;
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'HwPlayback shot: %{public}s', String(e));
    return null;
  }
}

/* Play one fixture for a bounded window and return the observations the cases assert on. */
interface PlayObs {
  hwAtStart: boolean;
  hwAfterSeek: boolean;
  drawn: number;
  drawnBeforeSeek: number;
  drawnAfterSeek: number;
  degraded: boolean;
}

async function playAndSeek(path: string, settleMs: number): Promise<PlayObs> {
  const h = native.createInstance();
  expect(h > 0).assertTrue();
  native.prepareH(h, path, 0);
  native.playH(h);
  await settle(300);                            /* pipeline fill (hardware priming ~50 ms) */
  const hwAtStart = native.isHwDecodeActive(h);
  const d0 = native.statusH(h).frames_drawn;
  await settle(settleMs);
  const d1 = native.statusH(h).frames_drawn;
  native.seekH(h, 1600000);                     /* ~40 % into the 4 s 420 fixture */
  await settle(600);
  const hwAfterSeek = native.isHwDecodeActive(h);
  const d2 = native.statusH(h).frames_drawn;
  await settle(settleMs);
  const d3 = native.statusH(h).frames_drawn;
  const degraded = native.isDegraded(h);
  const obs: PlayObs = {
    hwAtStart: hwAtStart,
    hwAfterSeek: hwAfterSeek,
    drawn: d3,
    drawnBeforeSeek: d1 - d0,
    drawnAfterSeek: d3 - d2,
    degraded: degraded,
  };
  hilog.info(DOMAIN, TAG,
    'HwPlayback %{public}s: hw %{public}d/%{public}d drawn %{public}d (+%{public}d / +%{public}d after seek) degraded %{public}d',
    path.substring(path.lastIndexOf('/') + 1), hwAtStart ? 1 : 0, hwAfterSeek ? 1 : 0,
    d3, obs.drawnBeforeSeek, obs.drawnAfterSeek, degraded ? 1 : 0);
  native.stopH(h);
  native.destroyInstance(h);
  return obs;
}

function checkFixture(label: string, obs: PlayObs): void {
  const diffs: string[] = [];
  if (onDevice()) {
    if (!obs.hwAtStart) { diffs.push('hwAtStart: false — a 4:2:0 fixture on a device must decode on hardware'); }
    if (!obs.hwAfterSeek) { diffs.push('hwAfterSeek: false — the hardware path must survive a seek (flush + restart)'); }
  } else if (obs.hwAtStart && !obs.hwAfterSeek) {
    /* The emulator's H.264 decoder can come up in sync buffer mode (HEVC create fails there);
     * when it does, a seek must not silently drop the session to software. */
    diffs.push('hardware path was active before the seek but not after it');
  }
  if (!(obs.drawnBeforeSeek > 0)) { diffs.push('no frames drawn before the seek (' + label + ')'); }
  if (!(obs.drawnAfterSeek > 0)) { diffs.push('no frames drawn after the seek (' + label + ')'); }
  if (obs.degraded) { diffs.push('degraded flag set during a short local playback'); }
  expect(diffs.join('\n')).assertEqual('');
}

export default function hwPlaybackTest() {
  describe('HwPlayback', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/hwplayback';
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }
      stage('hw-h264-420.mp4');
      stage('hw-h265-420.mp4');
      stage('golden-h264.mp4');
    })

    it('h264_420_playback_uses_hardware_and_survives_seek', 0, async () => {
      const obs = await playAndSeek(sandbox + '/hw-h264-420.mp4', 800);
      checkFixture('hw-h264-420.mp4', obs);
    })

    it('h265_420_playback_uses_hardware_and_survives_seek', 0, async () => {
      const obs = await playAndSeek(sandbox + '/hw-h265-420.mp4', 800);
      checkFixture('hw-h265-420.mp4', obs);
    })

    it('h264_444_golden_stays_on_software_main_path', 0, async () => {
      /* golden-h264.mp4 is High 4:4:4: hw_play_eligible rejects it before the decoder is even
       * created, so the main path never leaves software — the golden tests keep their shape. */
      const obs = await playAndSeek(sandbox + '/golden-h264.mp4', 800);
      const diffs: string[] = [];
      if (obs.hwAtStart || obs.hwAfterSeek) {
        diffs.push('a 4:4:4 stream was routed to the hardware decoder');
      }
      if (!(obs.drawnBeforeSeek > 0)) { diffs.push('no frames drawn before the seek (golden-h264.mp4)'); }
      if (!(obs.drawnAfterSeek > 0)) { diffs.push('no frames drawn after the seek (golden-h264.mp4)'); }
      expect(diffs.join('\n')).assertEqual('');
    })

    /* The hardwareDecode PREFERENCE (playback_set_hw_decode / native.setHwDecodeH): an eligible
     * 4:2:0 stream forced to software stays on software (every platform), and restoring the
     * preference re-opens the hardware path on a device.  Prepare-time: the choice is read when
     * prepare_core decides whether to open the hw session, so the test re-prepares to apply it.
     * The registry instance survives stop->prepare, carrying the per-instance preference. */
    it('hw_preference_forces_software_then_restores_hardware', 0, async () => {
      const path = sandbox + '/hw-h264-420.mp4';
      const h = native.createInstance();
      expect(h > 0).assertTrue();

      /* Preference OFF: force software even though the fixture is hardware-eligible. */
      native.setHwDecodeH(h, false);
      native.prepareH(h, path, 0);
      native.playH(h);
      await settle(700);
      const hwOff = native.isHwDecodeActive(h);
      const drawnOff = native.statusH(h).frames_drawn;
      native.stopH(h);
      expect(hwOff).assertFalse();          /* forced software is software on every platform */
      expect(drawnOff > 0).assertTrue();    /* and the picture still plays */

      /* Preference ON: the same instance, re-prepared, takes the hardware main path again. */
      native.setHwDecodeH(h, true);
      native.prepareH(h, path, 0);
      native.playH(h);
      await settle(700);
      const hwOn = native.isHwDecodeActive(h);
      const drawnOn = native.statusH(h).frames_drawn;
      native.stopH(h);
      native.destroyInstance(h);
      hilog.info(DOMAIN, TAG, 'HwPlayback preference: off hw %{public}d drawn %{public}d / on hw %{public}d drawn %{public}d',
        hwOff ? 1 : 0, drawnOff, hwOn ? 1 : 0, drawnOn);
      expect(drawnOn > 0).assertTrue();
      if (onDevice()) {
        expect(hwOn).assertTrue();          /* eligible 4:2:0 rides hardware on a device */
      }
    })

    /* hwdecode-availability: the probe the player's built-in decode button reads.  This test
     * HAP bundles @cy/harmonyos-hwdecode (libcyhwdecode.so), so the probe must answer true on a
     * device — the button is usable.  A host that omits the module gets false → greyed out with
     * the "未引入硬解SDK" hint. */
    it('hwdecode_availability_probe', 0, () => {
      const available = native.isHwDecodeAvailable();
      hilog.info(DOMAIN, TAG, 'HwPlayback availability: isHwDecodeAvailable=%{public}s',
        available ? 'true' : 'false');
      if (onDevice()) {
        expect(available).assertTrue();     /* the test bundle ships libcyhwdecode.so */
      }
    })

    /* The picture itself: hardware NV12 -> renderer_draw_hw -> GL readback, against the
     * software reference of the same fixture's frame 0 (tests/hw-decode/gen.py, PyAV).
     * Not byte-exact — different decoder and different YUV->RGB implementation — but a
     * wrong stride / swapped UV / P010-read-as-NV12 destroys the picture far beyond the
     * tolerance.  Device-only strict: the emulator's glReadPixels passthrough answers
     * garbage (the Screenshot suite's 2026-12-02 record), so there it is a record. */
    it('h264_420_hw_render_matches_software_reference', 0, async () => {
      expect(await waitFor(() => recorder.testSurfaces.shot.id !== '', 20000)).assertTrue();
      const s = recorder.testSurfaces.shot;
      const p = new FfmpegKernel();
      p.bind(s.id, s.w, s.h);
      setRenderFlip(p.handle, true);             /* upright screen (the page default), explicit */
      p.prepare(sandbox + '/hw-h264-420.mp4', 0);
      p.play();
      p.pause();                               /* park before the first draw (frame 0) */
      const shot = await shotOfNextDraw(p);
      const hw = native.isHwDecodeActive(p.handle);
      const pos = native.statusH(p.handle).position_us;
      p.stop();
      p.destroy();
      if (!onDevice()) {
        hilog.info(DOMAIN, TAG, 'HwPlayback render: emulator record only (hw %{public}d, shot %{public}s)',
          hw ? 1 : 0, shot ? 'ok' : 'null');
        return;
      }
      expect(hw).assertTrue();
      expect(shot !== null).assertTrue();
      expect(shot!.width === 320 && shot!.height === 240 ? '' :
        `readback ${shot!.width}x${shot!.height}`).assertEqual('');
      const got = new Uint8Array(shot!.buffer);
      /* Dump for host-side eyeballing regardless of the verdict (hdc file recv). */
      const dump8 = sandbox + '/hw-8bit-shot.rgba';
      const f8 = fs.openSync(dump8, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(f8.fd, got.buffer as ArrayBuffer);
      fs.closeSync(f8.fd);
      hilog.info(DOMAIN, TAG, 'HwPlayback render: pos %{public}d us, dump %{public}s', pos, dump8);
      const want = ctx.resourceManager.getRawFileContentSync('hw-ref-h264-frame0.bin');
      const W = 320, H = 240;
      let sum = 0, max = 0;
      /* With the upright flip the device screen is correct and glReadPixels answers bottom-up
       * (GL convention): flip the readback row to compare against the top-left reference. */
      for (let y = 0; y < H; y++) {
        const gy = H - 1 - y;
        for (let x = 0; x < W; x++) {
          const gi = (gy * W + x) * 4, ri = (y * W + x) * 4;
          for (let c = 0; c < 3; c++) {
            const d = Math.abs(got[gi + c] - want[ri + c]);
            sum += d;
            if (d > max) { max = d; }
          }
        }
      }
      const mean = sum / (W * H * 3);
      hilog.info(DOMAIN, TAG, 'HwPlayback render vs software: mean %{public}s max %{public}d',
        mean.toFixed(2), max);
      /* A correct NV12 upload lands within a few units (decoder/matrix rounding); a stride
       * or layout bug skews the gradient into double-digit mean error. */
      expect(mean < 12 ? '' : `hw render mean abs diff ${mean.toFixed(2)} (max ${max})`).assertEqual('');
    })

    /* The REAL 4K60 Main10 source over the bed (the ProtocolRegression real-4k60 case's
     * source): prove the 10-bit hardware output renders as a picture, and dump the readback
     * for host-side eyeballing (hdc file recv <sandbox>/hw-10bit-shot.rgba).  10-bit may
     * arrive as P010 (stride = 2*width) — if the upload reads it as 8-bit NV12 the picture
     * is garbage and the variance/mean checks below catch it.  Bed down records, not fails. */
    it('real_4k60_main10_hw_render_dump', 0, async () => {
      const host = onDevice() ? '192.168.50.220' : '10.0.2.2';
      const url = `ftp://cyp:cyp-pass@${host}:2121/bbb-4k60-hevc.mp4`;
      expect(await waitFor(() => recorder.testSurfaces.shot.id !== '', 20000)).assertTrue();
      const s = recorder.testSurfaces.shot;
      const p = new FfmpegKernel();
      p.bind(s.id, s.w, s.h);
      setRenderFlip(p.handle, true);             /* upright screen for the dump */
      let opened = true;
      try {
        opened = p.prepare(url, 0);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'HwPlayback 10bit: bed not ready — device-pending (%{public}s)', String(e));
        opened = false;
      }
      if (!opened) {
        p.destroy();
        return;
      }
      p.play();
      await settle(1200);
      const hw = native.isHwDecodeActive(p.handle);
      const drawn = native.statusH(p.handle).frames_drawn;
      /* The GL readback occasionally answers null on the first try (context scheduling); retry
       * a couple of times so the picture check is not skipped on a flaky first attempt. */
      let shot = await shotOfNextDraw(p);
      for (let attempt = 0; !shot && attempt < 2; attempt++) {
        shot = await shotOfNextDraw(p);
      }
      p.stop();
      p.destroy();
      hilog.info(DOMAIN, TAG, 'HwPlayback 10bit: hw %{public}d drawn %{public}d shot %{public}s',
        hw ? 1 : 0, drawn, shot ? `${shot.width}x${shot.height}` : 'null');
      expect(drawn > 0).assertTrue();
      if (onDevice()) {
        expect(hw).assertTrue();   /* Main10 4:2:0 must ride the hardware path on this device */
      }
      if (!onDevice() || !shot) {
        return;                                /* emulator readback is a record (see above) */
      }
      const got = new Uint8Array(shot.buffer);
      let min = 255, max = 0, sum = 0;
      for (let i = 0; i < got.length; i += 4) {
        const lum = (got[i] + got[i + 1] + got[i + 2]) / 3;
        if (lum < min) { min = lum; }
        if (lum > max) { max = lum; }
        sum += lum;
      }
      const mean = sum / (got.length / 4);
      hilog.info(DOMAIN, TAG, 'HwPlayback 10bit picture: lum min %{public}d max %{public}d mean %{public}s',
        Math.round(min), Math.round(max), mean.toFixed(1));
      /* The committed clip opens on the bright white "Big Buck Bunny" title card (~first 2 s).
       * A correct P010->NV12 narrow reads mean luma ~178; the old P010-as-NV12 misread collapsed
       * it to a dark green ~60.  Range + brightness together catch that regression. */
      expect(max - min > 60 ? '' : `picture flat: lum range ${Math.round(max - min)}`).assertEqual('');
      expect(mean > 100 ? '' : `picture too dark (P010 misread?): luma mean ${mean.toFixed(1)}`).assertEqual('');
      const dump = sandbox + '/hw-10bit-shot.rgba';
      const f = fs.openSync(dump, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(f.fd, got.buffer as ArrayBuffer);
      fs.closeSync(f.fd);
      hilog.info(DOMAIN, TAG, 'HwPlayback 10bit dump: %{public}s (%{public}dx%{public}d, top-down on device)',
        dump, shot.width, shot.height);
    })
  })
}