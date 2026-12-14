/*
 * Task 2.1's golden-file smoke test — the repo's first ohosTest.
 *
 * What it proves: our cross-built FFmpeg, running on a device, opens the three golden
 * files and enumerates the same streams the NATIVE ffprobe enumerated when the baseline
 * was written.  That is the whole value of the test.  A baseline produced by our own build
 * could only ever catch regressions; this one can catch wrongness, which is exactly why
 * the baseline is a different binary — see third_party/build/golden-snapshot.sh.
 *
 * The files reach the device through this module's rawfile.  tests/golden/ is the source
 * of truth and golden-snapshot.sh copies into here, because rawfile is the only place an
 * on-device test can read a file from.  They are then copied out to the sandbox, because
 * the demux layer wants a filesystem path and not bytes: resourceManager hands back a
 * buffer, and FFmpeg's HLS demuxer has to open the master playlist and then the variant
 * playlists it points at and then the segments those point at.  A buffer cannot do that.
 *
 * The comparison is field-by-field rather than a deep-equal so that a failure names the
 * field that disagreed.  The baseline's field names are the C struct's names verbatim for
 * the same reason — a mapping layer between the two is where a test starts agreeing with
 * itself instead of with the reference tool.
 */
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { probeStreams, ProbeResult, StreamInfo } from '../../../../Index';

/* The shape of tests/golden/expected.json, mirrored by hand.  It is the same field list as
 * the NAPI surface two levels up; it is spelled twice so that a change on one side has to
 * be looked at on the other rather than silently absorbed. */
interface ExpStream {
  index: number;
  codec_type: string;
  codec_name: string;
  profile: string;
  width: number;
  height: number;
  pix_fmt: string;
  sample_rate: number;
  channels: number;
  channel_layout: string;
  duration_us: number;
  nb_frames: number;
  language: string;
}

interface ExpFile {
  file: string;
  stages: string[];
  container: string;
  duration_us: number;
  nb_streams: number;
  streams: ExpStream[];
}

interface Expected {
  version: number;
  files: ExpFile[];
}

let ctx: common.Context;
let sandbox: string;
let baseline: Expected;

function base(p: string): string {
  const i: number = p.lastIndexOf('/');
  return i < 0 ? p : p.substring(i + 1);
}

/* String() on both sides, not ===.  The compiler already pins the type of each argument at
 * every call site below, so a number field can never be compared against a string field by
 * accident — and comparing as strings is what lets one helper serve both. */
function cmp(label: string, got: string | number, want: string | number, diffs: string[]): void {
  if (String(got) !== String(want)) {
    diffs.push(label + ': got ' + String(got) + ', want ' + String(want));
  }
}

function cmpStream(label: string, g: StreamInfo, w: ExpStream, diffs: string[]): void {
  cmp(label + '.index', g.index, w.index, diffs);
  cmp(label + '.codec_type', g.codec_type, w.codec_type, diffs);
  cmp(label + '.codec_name', g.codec_name, w.codec_name, diffs);
  cmp(label + '.profile', g.profile, w.profile, diffs);
  cmp(label + '.width', g.width, w.width, diffs);
  cmp(label + '.height', g.height, w.height, diffs);
  cmp(label + '.pix_fmt', g.pix_fmt, w.pix_fmt, diffs);
  cmp(label + '.sample_rate', g.sample_rate, w.sample_rate, diffs);
  cmp(label + '.channels', g.channels, w.channels, diffs);
  cmp(label + '.channel_layout', g.channel_layout, w.channel_layout, diffs);
  cmp(label + '.duration_us', g.duration_us, w.duration_us, diffs);
  cmp(label + '.nb_frames', g.nb_frames, w.nb_frames, diffs);
  cmp(label + '.language', g.language, w.language, diffs);
}

function cmpFile(f: ExpFile, got: ProbeResult, diffs: string[]): void {
  cmp(f.file + '.container', got.container, f.container, diffs);
  cmp(f.file + '.duration_us', got.duration_us, f.duration_us, diffs);
  cmp(f.file + '.nb_streams', got.nb_streams, f.nb_streams, diffs);
  cmp(f.file + '.streams.length', got.streams.length, f.streams.length, diffs);

  /* Compare the streams we both have even when the COUNTS disagree — the count mismatch is
   * already recorded above, and the fields of the streams that are there are the evidence
   * for why the count is wrong.  Asserting on the count first would hide all of it. */
  const n: number = Math.min(got.streams.length, f.streams.length);
  for (let i = 0; i < n; i++) {
    cmpStream(f.file + ' stream[' + i + ']', got.streams[i], f.streams[i], diffs);
  }
}

function stage(name: string): string {
  const data: Uint8Array = ctx.resourceManager.getRawFileContentSync(name);
  const path: string = sandbox + '/' + name;
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  fs.writeSync(file.fd, data.buffer as ArrayBuffer);
  fs.closeSync(file.fd);
  return path;
}

export default function goldenDemuxTest() {
  describe('GoldenDemux', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/golden';
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }

      const txt: string = util.TextDecoder.create('utf-8', { ignoreBOM: true })
        .decodeWithStream(ctx.resourceManager.getRawFileContentSync('expected.json'));
      baseline = JSON.parse(txt) as Expected;

      /* Stage everything every probe will need, not just the three files the probes are
       * named after.  The HLS master is the case that makes this a list rather than a
       * guess: the demuxer follows its variant playlists and then their init and media
       * segments, so staging only the master opens cleanly and reports ZERO streams —
       * which reads like a demuxer bug and is really a missing file.  golden-snapshot.sh
       * writes `stages` for exactly that reason. */
      let staged: number = 0;
      for (const f of baseline.files) {
        for (const s of f.stages) {
          stage(base(s));
          staged++;
        }
      }
      hilog.info(0xC123, 'cyplayer', 'staged %{public}d golden files into %{public}s',
        staged, sandbox);
    })

    it('golden_streams_match_the_native_baseline', 0, () => {
      const diffs: string[] = [];
      for (const f of baseline.files) {
        let got: ProbeResult;
        try {
          got = probeStreams(sandbox + '/' + base(f.file));
        } catch (e) {
          /* A probe that throws is a result, not an exception to rethrow — the other two
           * files still deserve to be checked, and one stack trace tells you less than
           * three lines of diff would. */
          diffs.push(f.file + ': probe threw ' + (e as Error).message);
          continue;
        }
        cmpFile(f, got, diffs);
      }
      /* The diff list IS the failure message: assertEqual prints what it actually got, so a
       * red run reads as the exact fields that disagreed instead of "[object Object]". */
      expect(diffs.join('\n')).assertEqual('');
    })
  })
}
