/*
 * Task 3.6's test — the 字幕轨 requirement's two scenarios (多字幕轨切换 / seek 后字幕对齐),
 * split the house way: the model's half is pure (the first four tests), the live half rides
 * the fixture and the bridge (the fifth, the AudioTrack test's shape — the test side owns a
 * PlayerCore and the events land on the JS thread through the tsfn).
 *
 * THE FIXTURE is 2.9's golden-sub.mkv (the multi-track source the golden planted — stream 2
 * fra GOLDEN-CUE-*, stream 3 spa PISTA-CUE-*), staged from the test module's rawfile like the
 * audio fixture.  The expected texts are the baseline's stripped forms (tests/golden/
 * expected_subs.json) — the stripping is the parse layer's own code, and the live path reaches
 * it through the same function, which is the point the test closes.
 *
 * THE LIVE TEST'S TIMING is the fixture's own cue schedule (cues at 0.523/2.523/4.523/6.523 s
 * — the +23 ms the baseline records): switch to spa near the top, the first spa cue lands
 * around half a second in; seek to 3 s mid-cue-TWO, the clear edge fires, and the first event
 * after the seek is CUE-TRES at 4.5 s (the measured input-seek semantics: the covering event
 * is NOT re-decoded — subtitles.h states it; the scenario asserts no stale, and the collector
 * sequence is the evidence).  Polls with slack; the emulator is the emulator.
 */
import { describe, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { PlayerCore, selectSubtitleTrack, seekTo, SubtitleModel } from '../../../../Index';

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

async function waitFor(cond: () => boolean, ms: number): Promise<boolean> {
  const t0 = Date.now();
  while (Date.now() - t0 < ms) {
    if (cond())
      return true;
    await settle(200);
  }
  return false;
}

export default function subtitlesTest() {
  describe('Subtitles', () => {
    /* --- the pure half: the model's contract (the component mirrors these) --- */

    it('feed_shows_and_the_window_unshows', 0, async () => {
      const m = new SubtitleModel();
      const seen: string[] = [];
      m.onTextChange = (t: string) => { seen.push(t); };
      m.feed(0, 0, 300000, 'CUE-A');                 /* a 300 ms window — short on purpose */
      expect(m.current).assertEqual('CUE-A');        /* 即时上屏 */
      await settle(700);
      expect(m.current).assertEqual('');             /* the window closed on its own */
      expect(seen.join('|')).assertEqual('CUE-A|');  /* the component's channel fired both edges */
      m.dispose();
    })

    it('a_new_event_replaces_immediately', 0, () => {
      const m = new SubtitleModel();
      m.feed(0, 0, 3000000, 'OLD-TRACK');
      m.feed(0, 0, 3000000, 'NEW-TRACK');            /* the switch's display half: replace */
      expect(m.current).assertEqual('NEW-TRACK');
      m.dispose();
    })

    it('clear_on_seek_leaves_nothing_stale', 0, () => {
      const m = new SubtitleModel();
      m.feed(0, 0, 3000000, 'CUE');
      m.clear();                                     /* the seek/switch edge */
      expect(m.current).assertEqual('');
      m.dispose();
    })

    it('a_future_cue_waits_its_window_from_its_start', 0, async () => {
      const m = new SubtitleModel();
      m.feed(0, 100000, 400000, 'SOON');             /* starts in 100 ms, runs 300 ms more */
      expect(m.current).assertEqual('SOON');
      await settle(600);                             /* past 400 ms from the media top */
      expect(m.current).assertEqual('');
      m.dispose();
    })

    /* --- the live half: the fixture, the switch, the seek (the spec's two scenarios) --- */

    it('the_live_switch_and_seek_align_the_events', 0, async () => {
      const d = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      /* The module context, not the bare app one — the AudioTrack test's route (the bare app
       * context answers an empty filesDir, and the path goes relative — measured). */
      const ctx: common.Context = d.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      const sandbox = ctx.filesDir;
      const data = ctx.resourceManager.getRawFileContentSync('golden-sub.mkv');
      const fixturePath = sandbox + '/golden-sub.mkv';
      const file = fs.openSync(fixturePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, data.buffer as ArrayBuffer);
      fs.closeSync(file.fd);

      const p = new PlayerCore();
      const got: string[] = [];                      /* the collector: clear / event texts, in order */
      p.onEvent((type: string, code: number, message: string,
                 startUs: number, endUs: number) => {
        if (type === 'subtitle-clear')
          got.push('clear');
        else if (type === 'subtitle')
          got.push(message);
      });
      expect(p.prepare(fixturePath, 0)).assertTrue();
      expect(p.play()).assertTrue();
      await settle(300);
      selectSubtitleTrack(3);                        /* the switch — spa track */
      /* The switch edge fires, then the first event whose PACKET the read reaches after the
       * switch lands.  Which cue that is depends on the startup read burst (the read runs
       * ahead while the queues are empty — UNO's packet can be consumed before the switch;
       * measured 2026-10-29, on this emulator it is).  The spec's promise is 字幕立即来自新轨:
       * the first event after the switch is from the NEW track — that is what is asserted. */
      await waitFor(() => got.length >= 2, 4000);
      expect(got[0]).assertEqual('clear');
      expect(got[1].startsWith('PISTA-')).assertTrue();
      seekTo(3000000);                               /* mid-cue-TWO — the clear edge, then align */
      /* The seek edge, then the first event at/after the target — the baseline's seek section
       * starts at TRES (the covering cue is not re-decoded; the measured input-seek semantics
       * subtitles.h records).  Nothing stale sits between the clear and it. */
      await waitFor(() => got.length >= 4, 4000);
      expect(got[2]).assertEqual('clear');
      expect(got[3]).assertEqual('PISTA-CUE-TRES-LINE-A\nPISTA-CUE-TRES-LINE-B');
      expect(p.stop()).assertTrue();
      expect(p.reset()).assertTrue();
    })
  })
}
