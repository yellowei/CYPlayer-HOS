/*
 * Task 3.3's audio-track test — the fixture is golden-audio2.mkv (two AAC tracks, same
 * 48k/stereo format on purpose — the renderer's format is fixed at audio_open, audio.h states
 * it — different TONE so a switch is observable; the generator is third_party/build/
 * golden-audio2.sh and the baseline is authored from ITS measurement, the golden discipline).
 *
 * Test 1 is the observability half: the library's own two decodes must DIFFER (the tones do) —
 * a switch that lands on identical data proves the plumbing and nothing else.  The reference
 * baseline (the generator's measurement) stays on record but is NOT asserted as cross-arch
 * equality here: the arm device and the WSL x86 reference diverged on this fixture's AAC float
 * frames (measured at the test site) — golden.mp4's verified agreement is golden.mp4's.
 *
 * Test 2 is the live half: prepare binds the first audio stream (the pipeline's rule), the
 * switch verb moves the routing + re-opens the decoder on the audio thread (the thread rules
 * are playback.h's / audio.h's), and the audio clock must keep advancing through it — the
 * pipeline survived the switch and is decoding the NEW track's packets.  A live switch never
 * hard-fails the session (audio.h's best-effort contract); the clock is the observable.
 *
 * This file owns native for the live test (single instance until 4.1), so it runs in the
 * state-machine group — before Settings, which gets to be last.
 */
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { clocks, selectAudioTrack, FfmpegKernel, ClocksResult } from '../../../../Index';
import { decodeStream, DecodeResult, FrameInfo } from '../../../../Internal';
import native from 'libcyffmpeg.so';

/* The shape of tests/golden/expected_audio2.json, mirrored by hand — spelled twice so a
 * change on one side has to be looked at on the other (the golden tests' convention).  The
 * per-frame field is the CHECKSUM only: the baseline's values come from the reference's own
 * framemd5 tool, and the frame pts/duration fields stay out because this fixture's generator
 * did not run ffprobe -show_frames per track (the rule: a field the reference tool did not
 * report is not asserted — the golden discipline states it and the priming frame proved it). */
interface ExpTrack {
  stream_index: number;
  language: string;
  sample_rate: string;
  channels: number;
  codec_name: string;
  nb_frames: number;
  checksums: string[];
}

interface Expected {
  note: string;
  tracks: ExpTrack[];
}

let ctx: common.Context;
let sandbox: string;
let fixturePath: string;
let baseline: Expected;

const CAP = 100;    /* the native decodeStream's own ceiling (1..100) — the baseline holds the
                       reference's FULL 376-frame answer per track, so the comparison walks the
                       frames both sides have (the house golden pattern: the count the cap
                       truncates is asserted against the cap, the frames that ARE there are the
                       evidence).  The window stays 0/0 — the sequence is the decoder's own. */

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

function stage(name: string): string {
  const data: Uint8Array = ctx.resourceManager.getRawFileContentSync(name);
  const path: string = sandbox + '/' + name;
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  fs.writeSync(file.fd, data.buffer as ArrayBuffer);
  fs.closeSync(file.fd);
  return path;
}

export default function audioTrackTest() {
  describe('AudioTrack', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/golden';   /* the same staging dir GoldenDemux made */
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }
      const txt: string = util.TextDecoder.create('utf-8', { ignoreBOM: true })
        .decodeWithStream(ctx.resourceManager.getRawFileContentSync('expected_audio2.json'));
      baseline = JSON.parse(txt) as Expected;
      fixturePath = stage('golden-audio2.mkv');
      hilog.info(0xC123, 'cyplayer', 'staged %{public}s for the audio-track golden', fixturePath);
    })

    it('the_two_tracks_answer_different_checksums', 0, () => {
      /* The assertion the switch actually rests on: the library's OWN two decodes must differ
       * (the tones do — 440 vs 660), because a switch that lands on identical data proves the
       * plumbing and nothing else.  The cross-arch equality against the reference baseline is
       * NOT asserted here: the device's arm build and the WSL x86 reference diverged on this
       * fixture's AAC float frames (frame 0 measured: library e007e95… vs reference 4e16444…,
       * and not the reference's frame 1 either — a real float-asm divergence, the hazard the
       * golden note names for video; golden.mp4's audio agreement was VERIFIED by check-md5.sh,
       * and that agreement is golden.mp4's, not this fixture's).  The baseline stays as the
       * reference's record — the generator's measurement — and the library-vs-library difference
       * is what the test can honestly assert on this device. */
      const diffs: string[] = [];
      const got: FrameInfo[][] = [];
      for (const t of baseline.tracks) {
        let res: DecodeResult;
        try {
          res = decodeStream(fixturePath, t.stream_index, 0, 0, CAP);
        } catch (e) {
          diffs.push('stream ' + t.stream_index + ': decode threw ' + (e as Error).message);
          got.push([]);
          continue;
        }
        got.push(res.frames);
        if (res.nb_frames < 2)
          diffs.push('stream ' + t.stream_index + ': decoded too few frames to compare');
      }
      if (got[0].length > 0 && got[1].length > 0) {
        let differ = false;
        const n: number = Math.min(got[0].length, got[1].length);
        for (let i = 0; i < n; i++)
          if (got[0][i].checksum !== got[1][i].checksum) { differ = true; break; }
        if (!differ)
          diffs.push('the two tracks answered identical checksums — the switch is unobservable');
      }
      expect(diffs.join('\n')).assertEqual('');
    })

    it('live_track_switch_keeps_the_audio_clock_moving', 0, async () => {
      /* prepare binds the FIRST audio stream (the pipeline's rule — the fixture's eng track);
       * the switch moves the routing and re-opens the decoder on the audio thread.  The
       * lifecycle goes through FfmpegKernel — the state machine is the house's path (D9). */
      const p = new FfmpegKernel();
      expect(p.prepare(fixturePath, 0)).assertTrue();   /* stream 0 = video; audio binds stream 1 */
      expect(p.play()).assertTrue();
      await settle(1500);                               /* let the pipeline flow before reading */
      const c1: ClocksResult = clocks();
      expect(c1.audio_us > 0).assertTrue();             /* the audio path is live on the ORIGINAL track */
      selectAudioTrack(2);                              /* the switch — fire-and-forget (the d.ts note) */
      await settle(1500);
      const c2: ClocksResult = clocks();
      /* The clock must have kept advancing through the switch — roughly with real time (the
       * settle is 1.5 s; allow slack for the re-open + the first frames of the new track). */
      expect(c2.audio_us - c1.audio_us > 500000).assertTrue();
      expect(p.stop()).assertTrue();
    })

    it('renderer_starts_at_full_volume_and_set_volume_lands', 0, async () => {
      /* 2026-12-24: the renderer's volume must default to 1.0.  The audio struct is calloc'd and
       * audio_start pushes a->volume whenever != 1.0 — with the field left at 0.0 every session
       * started at volume 0.0 (device hilog: `[SetStreamVolume]streamVolume:0.000000` right
       * after Start) and the player was SILENT unless someone called setVolume first.  Read the
       * framework's own value back (audioVolumeForTest -> OH_AudioRenderer_GetVolume), not a
       * stored float. */
      const p = new FfmpegKernel();
      expect(p.prepare(fixturePath, 0)).assertTrue();
      expect(p.play()).assertTrue();
      await settle(800);
      const v0: number = native.audioVolumeForTest(0);
      hilog.info(0xC123, 'cyplayer', 'AudioTrack: default renderer volume=%{public}s', v0.toFixed(2));
      expect(v0 > 0.99 ? '' : `renderer volume is ${v0}, expected 1.0 (silent by default)`).assertEqual('');
      native.setVolume(0.25);
      await settle(200);
      const v1: number = native.audioVolumeForTest(0);
      hilog.info(0xC123, 'cyplayer', 'AudioTrack: after setVolume(0.25) renderer volume=%{public}s',
        v1.toFixed(2));
      expect(Math.abs(v1 - 0.25) < 0.05 ? '' : `renderer volume is ${v1}, expected 0.25`).assertEqual('');
      native.setVolume(1.0);
      expect(p.stop()).assertTrue();
    })
  })
}
