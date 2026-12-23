/*
 * Task 2.8's test — the ffmpeg command-line entry, callable and concurrency-safe
 * (specs/protocol-support: 命令行调用 + 命令行调用并发安全).
 *
 * Scenario one is the spec's single frame grab: ffmpeg-style argv in (program name
 * included — the source project's convention), exit code 0 out, and a real PNG on the
 * other side.  "产出文件" has to mean a real file, so the magic bytes get checked — a
 * zero-byte promise is not a produced file.
 *
 * Scenario two is the task's 50-round stress, and the shape is one live playback per
 * round with a grab overlapping it, because the rawfile golden is 8 s and 50 grabs do not
 * fit inside 8 s.  Playback is re-armed every tenth round (stop, reset, re-prepare, play) so
 * every grab overlaps a RUNNING playback thread — the spec's 播放进行中, not its memory.
 * Every tenth round also fires three grabs at once (Promise.all): sequential grabs alone
 * would never put two ffmpeg_main calls in flight, and the library's internal lock
 * (ffmain.c) is the thing under test.  The async export is what makes that possible —
 * a synchronous one would run everything on the single JS thread and the mutex would
 * never see contention.
 *
 * The task's bar is "no crash" (压测 50 轮); the assertions make that checkable per
 * round: exit code 0, a real PNG, and a playback thread whose video clock is still
 * advancing.  A data-race symptom would show as exactly one of those three going wrong —
 * the same three the assertions watch.  (Sanitizers would be a wider net, but the task
 * names the bar, and the bar is crash-free.)
 *
 * Staging is duplicated from GoldenDemux.test.ets on purpose (the same rule that file
 * states: each suite runs on its own).
 */
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { ffmpegCommand } from '../../../../Internal';
import { PlayerCore, PlayerState, clocks } from '../../../../Index';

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

/* The source project's README shape, verbatim in spirit: -ss before -i (fast input
 * seek), image2 muxer, one frame, overwrite. */
function grab(outPath: string): Promise<number> {
  return ffmpegCommand(['ffmpeg', '-ss', '00:00:02', '-i', goldenPath,
                        '-f', 'image2', '-frames:v', '1', '-y', outPath]);
}

function isPng(path: string): boolean {
  const MAGIC: number[] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  if (!fs.accessSync(path))
    return false;
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
  const buf = new ArrayBuffer(8);
  const got: number = fs.readSync(file.fd, buf);
  fs.closeSync(file.fd);
  if (got < 8)
    return false;
  const bytes = new Uint8Array(buf);
  for (let i = 0; i < 8; i++) {
    if (bytes[i] !== MAGIC[i])
      return false;
  }
  return true;
}

/* A freshly-armed pipeline needs a moment before its clock can tick: frame 0 has pts 0
 * (not > 0), and the first tick lands with frame 1 (~40 ms at the golden's 25 fps).  The
 * clock check below wants "the pipeline is alive", not "it ticked within one grab". */
function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

/* Wait for the freshly-armed pipeline's first clock tick — bounded.  Measured on DEL-AL20
 * (2026-12-23): with 4 frame threads the first tick can land after the first grab has
 * already returned, so a single check right after the grab raced the pipeline's start.
 * Returns the ms waited, or -1 if the clock never ticked inside the bound. */
async function waitClock(boundMs: number): Promise<number> {
  const t0 = Date.now();
  while (Date.now() - t0 < boundMs) {
    if (clocks().video_us > 0)
      return Date.now() - t0;
    await settle(20);
  }
  return -1;
}

export default function ffmainTest() {
  describe('FfMain', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/ffmain';
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }
      goldenPath = stage('golden.mp4');
    })

    it('single_frame_grab_exits_zero_and_produces_a_real_png', 0, async (done: Function) => {
      const out = sandbox + '/grab_single.png';
      const rc = await grab(out);
      expect(rc).assertEqual(0);
      expect(isPng(out)).assertTrue();
      done();
    })

    it('fifty_rounds_of_grabs_during_live_playback_survive', 0, async (done: Function) => {
      const p = new PlayerCore();
      expect(p.prepare(goldenPath)).assertTrue();
      expect(p.play()).assertTrue();
      await settle(250);   /* let the pipeline start pacing before the first grab */
      for (let round = 1; round <= 50; round++) {
        const out = sandbox + '/grab_' + round + '.png';
        if (round % 10 === 0) {
          /* The contention rounds: three ffmpeg_main calls in flight at once, all
           * serialized by the library's internal lock, all during live playback. */
          const rcs: number[] = await Promise.all(
            [grab(out), grab(sandbox + '/grab_b1.png'), grab(sandbox + '/grab_b2.png')]);
          for (const rc of rcs)
            expect(rc).assertEqual(0);
          expect(isPng(out)).assertTrue();
          expect(isPng(sandbox + '/grab_b1.png')).assertTrue();
          expect(isPng(sandbox + '/grab_b2.png')).assertTrue();
        } else {
          expect(await grab(out)).assertEqual(0);
          expect(isPng(out)).assertTrue();
        }
        /* The pipeline is alive: pacing runs headless (playback.c's note), so a dead
         * pipeline shows as a stuck clock.  Checked before the re-arm, while the
         * playback thread that has been running since the last arm is still up.
         * Round 1 polls (the first tick races the fast grab, see waitClock); later rounds
         * reuse that proof — the clock has no way to go back to zero. */
        if (round === 1) {
          const waited = await waitClock(3000);
          hilog.info(0xC123, 'cyplayer', 'ffmain stress: first video clock tick %{public}d ms after grab 1',
            waited);
          expect(waited >= 0 ? '' : 'video clock never ticked within 3 s of grab 1').assertEqual('');
        } else {
          expect(clocks().video_us > 0).assertTrue();
        }
        if (round % 10 === 0) {
          expect(p.stop()).assertTrue();
          expect(p.reset()).assertTrue();   /* Stopped -> Idle; prepare needs Idle */
          expect(p.prepare(goldenPath)).assertTrue();
          expect(p.play()).assertTrue();
          await settle(250);   /* same reason as the initial arm */
        }
      }
      expect(p.stop()).assertTrue();
      expect(p.reset()).assertTrue();
      expect(p.getState()).assertEqual(PlayerState.Idle);
      hilog.info(0xC123, 'cyplayer', 'ffmain stress: 50 rounds done');
      done();
    })

    /* dav1d-av1 3.3 — a second, independent witness that AV1 has a software decoder: the
     * command entry's own decoder table.  The line this run leaves in the log is
     *   " V....D libdav1d  libdav1d AV1 decoder by VideoLAN"
     * while the hwaccel wrapper shows as plain "av1".  The suite cannot parse FFmpeg's log
     * (it goes through the library's log callback into hilog), so the test pins the exit
     * code and the evidence is grepped from the device log — recorded in integration.md. */
    it('decoder_listing_shows_libdav1d_for_av1', 0, async (done: Function) => {
      const rc = await ffmpegCommand(['ffmpeg', '-hide_banner', '-decoders']);
      expect(rc).assertEqual(0);
      done();
    })
  })
}
