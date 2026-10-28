/*
 * Task 2.9's golden-file test — the subtitle decode + parse layer (specs/player-core-ffmpeg
 * 字幕轨): the parsed event-sequence snapshot for BOTH tracks of the multi-track fixture, and
 * the seek-alignment check the spec's scenario asks for.
 *
 * The baseline is MEASURED on the reference decoder — the native WSL build, a different binary
 * from the thing under test — the same rule golden-snapshot.sh states for the stream snapshot
 * and expected_frames.json states for frames: a baseline produced by our own build could only
 * ever catch regressions; this one can catch wrongness.  The +23 ms every timestamp carries,
 * the stripped text, and the multi-line cue as ONE event with a real newline are recorded
 * measurements — see tests/golden/expected_subs.json, its generator
 * third_party/build/golden-sub.sh, and subtitles.h for what was measured and how.
 *
 * The fixture reaches the device through this module's rawfile like every other golden, and is
 * copied out to the sandbox because subtitles_parse wants a filesystem path.
 *
 * The comparison is field-by-field rather than a deep-equal so that a failure names the field
 * that disagreed.  The baseline's field names are the C struct's names verbatim for the same
 * reason — a mapping layer between the two is where a test starts agreeing with itself.
 *
 * The seek section of the baseline records only what the reference reported for a seek run
 * (no language — the same stream, and a baseline that fabricates a value asserts a thing the
 * reference never said).  So the seek test compares exactly the fields the baseline has.
 */
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { subtitleEvents, SubtitleEvent, SubtitleTrack } from '../../../../Index';

/* The shape of tests/golden/expected_subs.json, mirrored by hand — the same field list as the
 * NAPI surface; spelled twice so a change on one side has to be looked at on the other. */
interface ExpEvent {
  start_us: number;
  end_us: number;
  text: string;
}

interface ExpTrack {
  stream_index: number;
  language: string;
  events: ExpEvent[];
}

/* The seek section's tracks carry no language — see the header. */
interface ExpSeekTrack {
  stream_index: number;
  events: ExpEvent[];
}

interface ExpSeek {
  seek_us: number;
  tracks: ExpSeekTrack[];
}

interface Expected {
  version: number;
  fixture: string;
  tracks: ExpTrack[];
  seek: ExpSeek;
}

let ctx: common.Context;
let sandbox: string;
let baseline: Expected;
let fixturePath: string;

/* String() on both sides, not === — the same reasoning GoldenDemux states. */
function cmp(label: string, got: string | number, want: string | number, diffs: string[]): void {
  if (String(got) !== String(want)) {
    diffs.push(label + ': got ' + String(got) + ', want ' + String(want));
  }
}

function cmpEvent(label: string, g: SubtitleEvent, w: ExpEvent, diffs: string[]): void {
  cmp(label + '.start_us', g.start_us, w.start_us, diffs);
  cmp(label + '.end_us', g.end_us, w.end_us, diffs);
  cmp(label + '.text', g.text, w.text, diffs);
}

function cmpEvents(label: string, got: SubtitleEvent[], want: ExpEvent[], diffs: string[]): void {
  cmp(label + '.events.length', got.length, want.length, diffs);
  /* Compare the events we both have even when the COUNTS disagree — the count mismatch is
   * already recorded, and the events that ARE there are the evidence for why the count is
   * wrong.  Asserting on the count first would hide all of it. */
  const n: number = Math.min(got.length, want.length);
  for (let i = 0; i < n; i++) {
    cmpEvent(label + ' event[' + i + ']', got[i], want[i], diffs);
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

export default function subtitleGoldenTest() {
  describe('SubtitleGolden', () => {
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
        .decodeWithStream(ctx.resourceManager.getRawFileContentSync('expected_subs.json'));
      baseline = JSON.parse(txt) as Expected;

      fixturePath = stage(baseline.fixture);
      hilog.info(0xC123, 'cyplayer', 'staged %{public}s for the subtitle golden', fixturePath);
    })

    it('parsed_events_match_the_measured_baseline', 0, () => {
      const diffs: string[] = [];
      for (const t of baseline.tracks) {
        let got: SubtitleTrack;
        try {
          got = subtitleEvents(fixturePath, t.stream_index);
        } catch (e) {
          /* A parse that throws is a result, not an exception to rethrow — the other track
           * still deserves to be checked, and one stack trace tells you less than two lines
           * of diff would. */
          diffs.push('stream ' + t.stream_index + ': parse threw ' + (e as Error).message);
          continue;
        }
        cmp('track stream[' + t.stream_index + '].stream_index',
          got.stream_index, t.stream_index, diffs);
        cmp('track stream[' + t.stream_index + '].language', got.language, t.language, diffs);
        cmp('track stream[' + t.stream_index + '].nb_events',
          got.nb_events, t.events.length, diffs);
        cmpEvents('track stream[' + t.stream_index + ']', got.events, t.events, diffs);
      }
      expect(diffs.join('\n')).assertEqual('');
    })

    it('events_align_after_a_seek', 0, () => {
      const diffs: string[] = [];
      for (const t of baseline.seek.tracks) {
        let got: SubtitleTrack;
        try {
          got = subtitleEvents(fixturePath, t.stream_index, baseline.seek.seek_us);
        } catch (e) {
          diffs.push('stream ' + t.stream_index + ': seek threw ' + (e as Error).message);
          continue;
        }
        /* The scenario's assertion, stated plainly: no event that ended before the seek
         * target rides along, and the list starts at the first event that starts at or after
         * it — which is what the baseline's measured event list says, field for field. */
        for (const ev of got.events) {
          if (ev.end_us <= baseline.seek.seek_us) {
            diffs.push('stream ' + t.stream_index + ': stale event ending ' + ev.end_us +
              ' after seek to ' + baseline.seek.seek_us);
          }
        }
        cmpEvents('seek stream[' + t.stream_index + ']', got.events, t.events, diffs);
      }
      expect(diffs.join('\n')).assertEqual('');
    })
  })
}
