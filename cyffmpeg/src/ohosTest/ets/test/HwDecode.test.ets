/*
 * Task 2.3's hardware-decode test — the OH_AVCodec backend, the dispatch, and the fallback.
 *
 * Same baseline and same comparison rule as GoldenDecode.test.ets: the baseline comes from the
 * NATIVE FFmpeg build — the SOFTWARE decoder — so the software runs compare field for field,
 * and a hardware run compares only the fields the hardware path can report.  That subset is
 * decode_hw.h's contract, restated here so the test says what it compares:
 *   count, pts_us, key, width, height — comparable;
 *   pix_fmt — hardware answers NV12, software yuv420p: both right, not comparable;
 *   duration_us, pict_type — the hardware path does not report them: not comparable.
 *
 * THE DEVICE, and three facts this test is built on, all measured 2026-10-23.  The hwProbe
 * spike: on THIS emulator the AVC ladder passes and the HEVC ladder fails at create.  The data
 * path, measured the same day on the same emulator: the AVC decoder hands back input buffers
 * whose OH_AVBuffer_GetAddr answers NULL even inside the callback (buf pointer valid, addr 0) —
 * the buffers are not app-addressable, so no data can be fed and no frame comes out.  The ladder
 * passing is not the data path working, and the first-buffer probe in hw_backend_open is what
 * says so at init time.  So on THIS emulator both hardware asks are fallback runs — h264 by the
 * buffer answer, h265 by the ladder — and each reports the event; every walk here is a full walk
 * because every run here is the software path.  On a real device the h264 run is hardware and
 * its comparison flips to the subset (walkHw below, kept for that run), and the h265 expectation
 * flips too if the device has HEVC hardware; the assertions here are the emulator's, and say so.
 *
 * The fallback assertion is the spec's other half: the event fires (fell_back == 1) AND the run
 * completes on software with output matching the software baseline — 不中断播放 means the
 * fallback produces the same show, not an error.
 *
 * Staging is duplicated from GoldenDecode.test.ets on purpose (same rule as there): each suite
 * has to be able to run on its own.  Both fixtures are single self-contained files.
 */
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { decodeStream, DecodeResult, FrameInfo } from '../../../../Internal';
import { onDevice } from '../shared/InjectionRecorder';

const CAP: number = 100;

/* A baseline frame is a JSON object with a SUBSET of the fields — that subset is the whole
 * comparison rule, so the type says `Record` and not a fixed interface. */
interface ExpStream {
  file: string;
  stream_index: number;
  media_type: string;
  frames: Record<string, Object>[];
}

interface ExpectedFrames {
  version: number;
  cap: number;
  order: string;
  files: ExpStream[];
}

/* hw-expected.json (tests/hw-decode/gen.py): the pts/key/size a hardware-decodable 4:2:0
 * stream must produce.  golden-h264/h265 are 4:4:4 / RGB, so the platform decoders reject
 * them and those two tests exercise the runtime fallback; the 4:2:0 runs below are the ones
 * that walk the hardware path. */
let hwExpected: ExpectedFrames;

let ctx: common.Context;
let sandbox: string;
let baseline: ExpectedFrames;

function base(p: string): string {
  const i: number = p.lastIndexOf('/');
  return i < 0 ? p : p.substring(i + 1);
}

/* The device frame as a name -> string map, so the loops can be driven by the baseline's keys.
 * Everything is stringified because the baseline's numbers arrive as JSON numbers and its
 * strings as strings, and one comparison over both beats two that can be mixed up. */
function fields(f: FrameInfo): Record<string, string> {
  const m: Record<string, string> = {};
  m['n'] = String(f.n);
  m['pts_us'] = String(f.pts_us);
  m['duration_us'] = String(f.duration_us);
  m['key'] = String(f.key);
  m['pix_fmt'] = f.pix_fmt;
  m['pict_type'] = f.pict_type;
  m['width'] = String(f.width);
  m['height'] = String(f.height);
  m['sample_fmt'] = f.sample_fmt;
  m['sample_rate'] = String(f.sample_rate);
  m['channels'] = String(f.channels);
  m['channel_layout'] = f.channel_layout;
  m['nb_samples'] = String(f.nb_samples);
  m['checksum'] = f.checksum;
  return m;
}

function stage(name: string): string {
  const data: Uint8Array = ctx.resourceManager.getRawFileContentSync(name);
  const path: string = sandbox + '/' + name;
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  fs.writeSync(file.fd, data.buffer as ArrayBuffer);
  fs.closeSync(file.fd);
  return path;
}

function readJson(name: string): string {
  return util.TextDecoder.create('utf-8', { ignoreBOM: true })
    .decodeWithStream(ctx.resourceManager.getRawFileContentSync(name));
}

function baselineFor(file: string, idx: number): ExpStream {
  for (const s of baseline.files) {
    if (s.file === file && s.stream_index === idx) {
      return s;
    }
  }
  throw new Error('the baseline has no entry for ' + file + ' stream ' + idx +
    ' — regenerate expected_frames.json');
}

function hwBaselineFor(file: string, idx: number): ExpStream {
  for (const s of hwExpected.files) {
    if (s.file === file && s.stream_index === idx) {
      return s;
    }
  }
  throw new Error('hw-expected.json has no entry for ' + file + ' stream ' + idx +
    ' — regenerate with tests/hw-decode/gen.py');
}

function haveOf(got: DecodeResult): Record<string, string>[] {
  const have: Record<string, string>[] = [];
  for (const f of got.frames) {
    have.push(fields(f));
  }
  return have;
}

/* The full walk — the rule GoldenDecode.test.ets states at length: walk the BASELINE's keys,
 * and a key the baseline lacks is not asserted.  Every run on THIS emulator is the software
 * path (both hardware asks fall back — see the header), so every walk here is this one. */
function walkFull(label: string, want: Record<string, Object>[], have: Record<string, string>[],
                  diffs: string[]): void {
  if (want.length !== have.length) {
    diffs.push(label + '.length: got ' + have.length + ', want ' + want.length);
  }
  const n: number = Math.min(want.length, have.length);
  for (let i = 0; i < n; i++) {
    for (const k of Object.keys(want[i])) {
      const g: string | undefined = have[i][k];
      if (g === undefined) {
        diffs.push(label + ' frame[' + i + '].' + k + ': the device has no such field');
      } else if (g !== String(want[i][k])) {
        diffs.push(label + ' frame[' + i + '].' + k + ': got ' + g + ', want ' + String(want[i][k]));
      }
    }
  }
}

/* The hardware walk: only the fields the hardware path can report — decode_hw.h's contract.
 * The baseline has the others (duration, pict_type, its own pix_fmt); comparing those here
 * would assert a thing the hardware never says.  Kept for the real-device run, where the h264
 * ask is hardware; on this emulator the buffers are not app-addressable, so no run here uses
 * it (measured 2026-10-23 — see the header). */
const HW_KEYS: string[] = ['pts_us', 'key', 'width', 'height'];
function walkHw(label: string, want: Record<string, Object>[], have: Record<string, string>[],
                diffs: string[]): void {
  if (want.length !== have.length) {
    diffs.push(label + '.length: got ' + have.length + ', want ' + want.length);
  }
  const n: number = Math.min(want.length, have.length);
  for (let i = 0; i < n; i++) {
    for (const k of HW_KEYS) {
      const w: Object | undefined = want[i][k];
      if (w === undefined) {
        diffs.push(label + ' frame[' + i + '].' + k + ': the baseline has no such field');
      } else if (have[i][k] !== String(w)) {
        diffs.push(label + ' frame[' + i + '].' + k + ': got ' + have[i][k] + ', want ' + String(w));
      }
    }
  }
}

export default function hwDecodeTest() {
  describe('HwDecode', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/golden';
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }

      baseline = JSON.parse(readJson('expected_frames.json')) as ExpectedFrames;
      hwExpected = JSON.parse(readJson('hw-expected.json')) as ExpectedFrames;
      stage('golden-h264.mp4');
      stage('golden-h265.mp4');
      stage('hw-h264-420.mp4');
      stage('hw-h265-420.mp4');
    })

    it('h264_falls_back_on_the_emulator_and_the_run_continues', 0, () => {
      const want: ExpStream = baselineFor('golden-h264.mp4', 0);
      const got: DecodeResult = decodeStream(sandbox + '/golden-h264.mp4', 0, 0, 0, CAP, true);
      const diffs: string[] = [];
      if (onDevice()) {
        /* Measured 2026-12-06 on DEL-AL20: the AVC ladder passes (7.1's hwProbe) but the
         * framework still hands out no app-addressable buffer — GetAddr answers NULL, so the
         * ask falls back, exactly what the 1.4/2.3 table records.  Both answers are legal; the
         * walk follows whichever path actually ran.  (This branch used to demand hardware on
         * any device, which was the pre-measurement hope, not an account.) */
        if (got.stats.fell_back === 0) {
          walkHw('golden-h264.mp4[0] hardware', want.frames, haveOf(got), diffs);
        } else {
          hilog.info(0xC123, 'cyplayer', 'h264 on the device fell back — full walk vs the software baseline');
          walkFull('golden-h264.mp4[0] software fallback', want.frames, haveOf(got), diffs);
        }
      } else {
        if (got.stats.fell_back !== 1) {
          diffs.push('fell_back: got ' + got.stats.fell_back +
            ', want 1 — the AVC ladder passes on this emulator, but its input buffers are not ' +
            'app-addressable (GetAddr answers NULL inside the callback, measured 2026-10-23), ' +
            'so the first-buffer probe falls back');
        }
        /* The full walk, not the subset: the fallback IS the software path, so every field the
         * baseline has is comparable here — that is what 不中断播放 looks like in data. */
        walkFull('golden-h264.mp4[0] software fallback', want.frames, haveOf(got), diffs);
      }
      hilog.info(0xC123, 'cyplayer', 'h264 fallback run: %{public}d frames, fell_back %{public}d',
        got.frames.length, got.stats.fell_back);
      expect(diffs.join('\n')).assertEqual('');
    })

    it('h265_falls_back_to_software_and_the_run_continues', 0, () => {
      const want: ExpStream = baselineFor('golden-h265.mp4', 0);
      const got: DecodeResult = decodeStream(sandbox + '/golden-h265.mp4', 0, 0, 0, CAP, true);
      const diffs: string[] = [];
      if (onDevice()) {
        /* The header's hedge is a conditional, not a pin: the expectation flips only IF the
         * device has HEVC hardware.  Hardware answer → the subset walk; fallback answer → the
         * full walk stands (the fallback contract, 不中断播放, is comparable either way) and the
         * log names which path ran. */
        if (got.stats.fell_back === 0) {
          walkHw('golden-h265.mp4[0] hardware', want.frames, haveOf(got), diffs);
        } else {
          hilog.info(0xC123, 'cyplayer', 'h265 on the device fell back — full walk vs the software baseline');
          walkFull('golden-h265.mp4[0] software fallback', want.frames, haveOf(got), diffs);
        }
      } else {
        if (got.stats.fell_back !== 1) {
          diffs.push('fell_back: got ' + got.stats.fell_back +
            ', want 1 — the HEVC ladder fails at create on this emulator (measured 2026-10-23), so this run is the fallback case');
        }
        /* The full walk, not the subset: the fallback IS the software path, so every field the
         * baseline has is comparable here — that is what 不中断播放 looks like in data. */
        walkFull('golden-h265.mp4[0] software fallback', want.frames, haveOf(got), diffs);
      }
      hilog.info(0xC123, 'cyplayer', 'h265 fallback run: %{public}d frames, fell_back %{public}d',
        got.frames.length, got.stats.fell_back);
      expect(diffs.join('\n')).assertEqual('');
    })

    it('h264_software_control_matches_the_baseline_fully', 0, () => {
      const want: ExpStream = baselineFor('golden-h264.mp4', 0);
      const got: DecodeResult = decodeStream(sandbox + '/golden-h264.mp4', 0, 0, 0, CAP, false);
      const diffs: string[] = [];
      if (got.stats.fell_back !== 0) {
        diffs.push('fell_back: got ' + got.stats.fell_back + ', want 0 — software was asked, so no event fires');
      }
      walkFull('golden-h264.mp4[0] software control', want.frames, haveOf(got), diffs);
      hilog.info(0xC123, 'cyplayer', 'h264 software control: %{public}d frames, fell_back %{public}d',
        got.frames.length, got.stats.fell_back);
      expect(diffs.join('\n')).assertEqual('');
    })

    /* The hardware path itself: 4:2:0 streams the platform decoder can actually decode
     * (hw-h264-420.mp4 / hw-h265-420.mp4 — 320x240, 100 frames, key every 25, no B-frames).
     * On a device the ask must run on hardware (fell_back == 0); on the emulator either path
     * is accepted because the compared fields are the same on both.  The walk is walkHw on
     * both paths: pts_us / key / width / height are what the hardware reports, and software
     * produces the same values. */
    it('h264_420_runs_on_hardware_and_reports_pts_key_size', 0, () => {
      const want: ExpStream = hwBaselineFor('hw-h264-420.mp4', 0);
      const got: DecodeResult = decodeStream(sandbox + '/hw-h264-420.mp4', 0, 0, 0, CAP, true);
      const diffs: string[] = [];
      if (onDevice() && got.stats.fell_back !== 0) {
        diffs.push('fell_back: got ' + got.stats.fell_back + ', want 0 — a 4:2:0 H.264 stream must stay on the hardware decoder');
      }
      walkHw('hw-h264-420.mp4[0] hardware', want.frames, haveOf(got), diffs);
      hilog.info(0xC123, 'cyplayer', 'h264 420 run: %{public}d frames, fell_back %{public}d',
        got.frames.length, got.stats.fell_back);
      expect(diffs.join('\n')).assertEqual('');
    })

    it('h265_420_runs_on_hardware_and_reports_pts_key_size', 0, () => {
      const want: ExpStream = hwBaselineFor('hw-h265-420.mp4', 0);
      const got: DecodeResult = decodeStream(sandbox + '/hw-h265-420.mp4', 0, 0, 0, CAP, true);
      const diffs: string[] = [];
      if (onDevice() && got.stats.fell_back !== 0) {
        diffs.push('fell_back: got ' + got.stats.fell_back + ', want 0 — a 4:2:0 HEVC stream must stay on the hardware decoder');
      }
      walkHw('hw-h265-420.mp4[0] hardware', want.frames, haveOf(got), diffs);
      hilog.info(0xC123, 'cyplayer', 'h265 420 run: %{public}d frames, fell_back %{public}d',
        got.frames.length, got.stats.fell_back);
      expect(diffs.join('\n')).assertEqual('');
    })
  })
}
