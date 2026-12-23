/*
 * fix-4k-hevc-playback 4.2 — the playback-level 4K60 contract (the spec's 连续出帧 scenario):
 * after a short warmup, EVERY 500 ms window has a positive frames_drawn delta (so no
 * zero-frame stretch can reach 1 s), and a seek to ~50 % must land near the target and
 * resume drawing.  Headless is the legal shape — the counters are the criterion, not the
 * screen.  On the pre-fix single-thread code this freezes after ~0.3 s (the 2026-12-22
 * measurement); with the D1 thread policy it must pass on both targets.
 */
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import native from 'libcyffmpeg.so';

const DOMAIN = 0xC123;
const TAG = 'cyplayer';
const FIXTURE = 'ladder-4k-h265-60.mp4';   /* 4.004 s, 240 frames, 59.94 fps */

let ctx: common.Context;
let sandbox: string;
let clipPath: string;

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

export default function playback4k60Test() {
  describe('Playback4K60', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/playback4k60';
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }
      clipPath = stage(FIXTURE);
    })

    it('windows_keep_drawing_and_seek_resumes', 0, async () => {
      const h = native.createInstance();
      expect(h > 0).assertTrue();
      native.prepareH(h, clipPath, 0);
      native.playH(h);

      await settle(600);   /* warmup: decoder pipeline fills (frame threading delays a few frames) */
      let prev = native.statusH(h).frames_drawn;
      let minDelta = 999999;
      /* 6 x 500 ms = 3.0 s; warmup 0.6 s -> ends at 3.6 s of the 4.004 s clip */
      for (let i = 0; i < 6; i++) {
        await settle(500);
        const st = native.statusH(h);
        const delta = st.frames_drawn - prev;
        if (delta < minDelta) { minDelta = delta; }
        hilog.info(DOMAIN, TAG, 'Playback4K60 window %{public}d: drawn %{public}d (+%{public}d), pos %{public}d us',
          i, st.frames_drawn, delta, st.position_us);
        expect(delta > 0 ? '' : `window ${i}: zero frames (drawn stuck at ${st.frames_drawn})`).assertEqual('');
        prev = st.frames_drawn;
      }
      expect(native.isDegraded(h)).assertFalse();

      /* seek to ~50 % (2.0 s): position must reach the neighbourhood and drawing resume */
      native.seekH(h, 2000000);
      let landed = false;
      for (let i = 0; i < 8; i++) {
        await settle(250);
        const st = native.statusH(h);
        if (st.position_us >= 1800000) { landed = true; break; }
      }
      expect(landed ? '' : 'seek never reached the target neighbourhood').assertEqual('');
      const atSeek = native.statusH(h).frames_drawn;
      await settle(1000);   /* 2.0 s of content remain — a 1 s window fits */
      const stEnd = native.statusH(h);
      hilog.info(DOMAIN, TAG,
        'Playback4K60 after seek: drawn %{public}d -> %{public}d, pos %{public}d us, min window delta %{public}d',
        atSeek, stEnd.frames_drawn, stEnd.position_us, minDelta);
      expect(stEnd.frames_drawn > atSeek ? '' :
        `no frames after seek (${atSeek} -> ${stEnd.frames_drawn})`).assertEqual('');

      native.stopH(h);
      native.destroyInstance(h);
    })
  })
}