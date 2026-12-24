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
import { onDevice } from '../shared/InjectionRecorder';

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
  })
}