/*
 * Task 2.2's golden-file test — the decode thread, the frame queue, and the buffering window.
 *
 * Same principle as the 2.1 test above it, same reason: the baseline
 * (tests/golden/expected_frames.json) comes from the NATIVE FFmpeg build, not from this one,
 * so it can catch wrongness and not only regressions.  See third_party/build/golden-frames.sh.
 *
 * THE COMPARISON RULE, and it is the interesting part: the test walks the BASELINE's keys and
 * compares those.  A field the baseline does not have is not asserted, because the generator
 * drops anything the reference tool did not report — ffprobe's audio frame record has no
 * sample_rate at all, and the AAC priming frame has no duration.  A baseline that fabricated a
 * value there would be asserting a thing the reference tool never said, and the device side —
 * whose AVFrame does carry a real sample_rate — would fail on it forever.
 *
 * Four assertions, and each one is the spec's own words or a measured fact:
 *   1. the first 100 frames of every stream match, with the window wide open (0/0, no ceiling)
 *      so nothing is dropped and the sequence is the decoder's own;
 *   2. over the ceiling the queue SHRINKS by dropping non-key data, and playback continues —
 *      the spec's 缓冲窗口超限收缩 scenario, verbatim.  The queue still sits ABOVE the ceiling
 *      (measured 1.56 s on a 1.0 s window): the policy's lever is dropping non-key frames, the
 *      head is a key frame it may not evict, and every later key frame stacks on top;
 *   3. max < min means 2 x min — the spec's rule, checked on the effective window;
 *   4. on an AUDIO stream the policy fires and can do nothing, because every AAC frame is a
 *      key frame (counted in the baseline: 0 non-key out of 100 on all six audio streams).  So
 *      the queue grows past the ceiling instead of shrinking to it.  That is a fact about AAC,
 *      and asserting it is what stops the next person from "fixing" the policy by dropping key
 *      frames, which would orphan every frame decoded against them.
 *
 * Staging is duplicated from GoldenDemux.test.ets on purpose rather than factored into a
 * shared helper: each suite has to be able to run on its own, and in a test tree that is worth
 * more than fifteen lines.  It reads the stage list out of expected.json — the same list 2.1
 * uses — because the HLS master needs its whole tree on disk and a second list would drift.
 */
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { decodeStream, DecodeResult, FrameInfo } from '../../../../Internal';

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

interface StageFile {
  file: string;
  stages: string[];
}

interface Stages {
  version: number;
  files: StageFile[];
}

let ctx: common.Context;
let sandbox: string;
let baseline: ExpectedFrames;

function base(p: string): string {
  const i: number = p.lastIndexOf('/');
  return i < 0 ? p : p.substring(i + 1);
}

/* The device frame as a name -> string map, so the loop can be driven by the baseline's keys.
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

export default function goldenDecodeTest() {
  describe('GoldenDecode', () => {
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

      const stages: Stages = JSON.parse(readJson('expected.json')) as Stages;
      let staged: number = 0;
      for (const f of stages.files) {
        for (const s of f.stages) {
          stage(base(s));
          staged++;
        }
      }
      /* Task 2.3's fixtures are in the frames baseline but not in the 2.1 stage list — the 2.1
       * snapshot scope stayed the three originals — and each is a single self-contained file, so
       * the frames baseline's own file list is what needs staging.  The originals get staged
       * twice (TRUNC, same bytes); harmless. */
      for (const f of baseline.files) {
        stage(base(f.file));
        staged++;
      }
      hilog.info(0xC123, 'cyplayer', 'decode test: staged %{public}d files, baseline has ' +
        '%{public}d streams at cap %{public}d in %{public}s order',
        staged, baseline.files.length, baseline.cap, baseline.order);
    })

    it('decoded_frames_match_the_native_baseline', 0, () => {
      const diffs: string[] = [];
      for (const s of baseline.files) {
        let got: DecodeResult;
        try {
          /* 0/0 — no ceiling, so nothing is ever dropped and the sequence the decoder emits is
           * the sequence the reference tool saw.  A window here would make the comparison
           * compare the policy instead of the decoder. */
          got = decodeStream(sandbox + '/' + base(s.file), s.stream_index, 0, 0, CAP);
        } catch (e) {
          diffs.push(s.file + '[' + s.stream_index + ']: decode threw ' + (e as Error).message);
          continue;
        }
        const label: string = s.file + '[' + s.stream_index + '] ' + s.media_type;
        if (got.frames.length !== s.frames.length) {
          diffs.push(label + '.length: got ' + got.frames.length + ', want ' + s.frames.length);
        }
        const n: number = Math.min(got.frames.length, s.frames.length);
        const have: Record<string, string>[] = [];
        for (let i = 0; i < n; i++) {
          have.push(fields(got.frames[i]));
        }
        for (let i = 0; i < n; i++) {
          const want: Record<string, Object> = s.frames[i];
          for (const k of Object.keys(want)) {
            const g: string | undefined = have[i][k];
            if (g === undefined) {
              diffs.push(label + ' frame[' + i + '].' + k + ': the device has no such field');
            } else if (g !== String(want[k])) {
              diffs.push(label + ' frame[' + i + '].' + k + ': got ' + g + ', want ' + String(want[k]));
            }
          }
        }
      }
      expect(diffs.join('\n')).assertEqual('');
    })

    it('over_the_ceiling_the_queue_shrinks_by_dropping_nonkey_frames', 0, () => {
      /* golden.mp4 stream 0, because the policy needs non-key frames to act on and this stream
       * has 91 of them in the first 100 (counted in the baseline).  min 0.5 s, max 1.0 s: 1.0 s
       * of this stream is 25 frames, comfortably under the queue's 128-frame capacity, so what
       * is measured is the window and not the capacity. */
      const got: DecodeResult = decodeStream(sandbox + '/golden.mp4', 0, 0.5, 1.0, CAP);
      const diffs: string[] = [];
      if (got.stats.window_min_us !== 500000) {
        diffs.push('window_min_us: got ' + got.stats.window_min_us + ', want 500000');
      }
      if (got.stats.window_max_us !== 1000000) {
        diffs.push('window_max_us: got ' + got.stats.window_max_us + ', want 1000000');
      }
      if (got.stats.shrank !== 1) {
        diffs.push('the policy never fired — the buffered duration never reached the ceiling');
      }
      if (got.stats.dropped_nonkey <= 0) {
        diffs.push('dropped_nonkey: got ' + got.stats.dropped_nonkey + ', want > 0');
      }
      /* The window fired and the policy acted — and the queue still sits ABOVE the ceiling, which
       * is what decode.h's policy predicts: the only lever the spec gives is dropping NON-KEY
       * frames, the queue's oldest end is the stream's first key frame, and the policy may not
       * evict that.  So once the ceiling is reached, every later key frame stacks on top of it —
       * measured 1.56 s here: 25 frames fill the 1.0 s window, then 14 key frames at 40 ms each
       * (39 through, 161 dropped).  The batch-drain consumer never drains mid-run, so the drift
       * accumulates over the whole run; in the real player the playback clock drains the head and
       * eviction resumes. */
      if (got.stats.peak_buffered_us <= 1000000) {
        diffs.push('peak_buffered_us: got ' + got.stats.peak_buffered_us +
          ', want > 1000000 — the window fired and the queue sits above it');
      }
      /* "播放继续" is part of the scenario, so a run that shrank itself down to nothing is a
       * failure and not a success with a side effect. */
      if (got.frames.length === 0) {
        diffs.push('no frames came through — the scenario says playback continues');
      }
      hilog.info(0xC123, 'cyplayer', 'shrink run: %{public}d frames, dropped %{public}d, peak %{public}d',
        got.frames.length, got.stats.dropped_nonkey, got.stats.peak_buffered_us);
      expect(diffs.join('\n')).assertEqual('');
    })

    it('max_below_min_becomes_twice_min', 0, () => {
      /* The spec's rule, and the only arithmetic in the decode layer.  The MIN is not doubled —
       * the rule only ever moves the ceiling. */
      const got: DecodeResult = decodeStream(sandbox + '/golden.mp4', 0, 1.0, 0.5, CAP);
      const diffs: string[] = [];
      if (got.stats.window_min_us !== 1000000) {
        diffs.push('window_min_us: got ' + got.stats.window_min_us + ', want 1000000 (unchanged)');
      }
      if (got.stats.window_max_us !== 2000000) {
        diffs.push('window_max_us: got ' + got.stats.window_max_us + ', want 2000000 (2 x min)');
      }
      if (got.stats.dropped_nonkey <= 0) {
        diffs.push('dropped_nonkey: got ' + got.stats.dropped_nonkey + ', want > 0');
      }
      /* Same drift as the shrink test, at the doubled ceiling: the window fills (2.0 s = 50
       * frames), then key frames stack on top of it because the head is a key frame the policy
       * may not evict.  Measured 2.48 s. */
      if (got.stats.peak_buffered_us <= 2000000) {
        diffs.push('peak_buffered_us: got ' + got.stats.peak_buffered_us +
          ', want > 2000000 — the window fired and the queue sits above it');
      }
      expect(diffs.join('\n')).assertEqual('');
    })

    it('audio_has_nothing_it_is_allowed_to_drop', 0, () => {
      /* Measured in the baseline: 0 non-key frames out of 100 on every audio stream.  Every AAC
       * frame is a key frame, because AAC has no inter-frame dependency — so the policy fires
       * (the ceiling IS exceeded) and then has nothing it is allowed to drop: it may not drop a
       * key frame, and there is no non-key frame to evict.  The queue therefore grows PAST the
       * ceiling, to its capacity, and nothing is dropped.
       *
       * Asserting this is the point.  It is a fact about AAC, not a gap in the policy, and
       * without a test the next reasonable person will "fix" the policy by letting it drop key
       * frames — which breaks the decode order of everything behind them. */
      const got: DecodeResult = decodeStream(sandbox + '/golden.mp4', 2, 0.5, 1.0, CAP);
      const diffs: string[] = [];
      if (got.stats.dropped_nonkey !== 0) {
        diffs.push('dropped_nonkey: got ' + got.stats.dropped_nonkey + ', want 0 — nothing here is non-key');
      }
      if (got.stats.shrank !== 1) {
        diffs.push('the policy should still have FIRED (the ceiling was exceeded), with nothing to do');
      }
      if (got.stats.peak_buffered_us <= 1000000) {
        diffs.push('peak_buffered_us: got ' + got.stats.peak_buffered_us +
          ', want > 1000000 — with nothing to drop the queue grows past the ceiling');
      }
      hilog.info(0xC123, 'cyplayer', 'audio run: %{public}d frames, dropped %{public}d, peak %{public}d',
        got.frames.length, got.stats.dropped_nonkey, got.stats.peak_buffered_us);
      expect(diffs.join('\n')).assertEqual('');
    })
  })
}
