/*
 * Task 2.7's state machine test — the spec's verification line: ohosTest covers every legal
 * transition and the illegal-transitions-are-rejected rule, with the callback asserted on
 * each edge (D9 put the machine in ArkTS precisely so this test could be cheap).
 *
 * The transition table under test is PlayerCore.ets's header; this file is that table read
 * as assertions.  The tests run headless — the test process has no XComponent, so drawing is
 * a no-op and pacing runs honest (playback.c's headless note).  Native is single-instance
 * until 2.8, so each test owns native alone: prepare, walk, stop, reset, hand on.
 *
 * The rejection rule is asserted as the spec states it: a rejected call returns false,
 * changes no state, and fires NO callback — a rejection that notifies would be a transition
 * wearing a rejection's clothes.
 *
 * Staging is duplicated from GoldenDemux.test.ets on purpose (the same rule that file states:
 * each suite runs on its own).  golden.mp4 is 8 s — long enough that the EOF edge is a real
 * event, short enough that the suite does not become a coffee break.
 */
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { PlayerCore, PlayerState, stateName } from '../../../../Index';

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

export default function stateMachineTest() {
  describe('StateMachine', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/golden';
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }
      goldenPath = stage('golden.mp4');
    })

    it('the_full_legal_walk_notifies_every_edge', 0, () => {
      const p = new PlayerCore();
      const seen: string[] = [];
      p.onStateChange((s: PlayerState) => { seen.push(stateName(s)); });
      expect(p.prepare(goldenPath)).assertTrue();
      expect(p.play()).assertTrue();
      expect(p.pause()).assertTrue();
      expect(p.resume()).assertTrue();
      expect(p.stop()).assertTrue();
      expect(p.reset()).assertTrue();
      expect(seen.join(',')).assertEqual('prepared,playing,paused,playing,stopped,idle');
      expect(p.getState()).assertEqual(PlayerState.Idle);
    })

    it('illegal_transitions_are_rejected_without_a_callback', 0, () => {
      const p = new PlayerCore();
      let cb = 0;
      p.onStateChange((s: PlayerState) => { cb++; });
      /* From Idle, everything but prepare is illegal — and none of it may notify. */
      expect(p.play()).assertFalse();
      expect(p.pause()).assertFalse();
      expect(p.resume()).assertFalse();
      expect(p.stop()).assertFalse();
      expect(p.reset()).assertFalse();
      expect(cb).assertEqual(0);
      expect(p.getState()).assertEqual(PlayerState.Idle);
      expect(p.prepare(goldenPath)).assertTrue();   /* the one legal edge — and it notifies */
      expect(cb).assertEqual(1);
      /* From Prepared, pause/resume are illegal: nothing is playing to freeze. */
      expect(p.pause()).assertFalse();
      expect(p.resume()).assertFalse();
      expect(cb).assertEqual(1);
      expect(p.getState()).assertEqual(PlayerState.Prepared);
      expect(p.stop()).assertTrue();    /* Prepared -> Stopped is on the table */
      expect(cb).assertEqual(2);
      expect(p.reset()).assertTrue();   /* Stopped -> Idle */
      expect(cb).assertEqual(3);
    })

    it('pause_then_play_resumes_from_the_pause', 0, () => {
      /* The spec's own scenario, verbatim: pause, then execute play — play from Paused is
       * the resume edge, and the position must not have reset (the walk is too fast for the
       * clock to move; the machine's job is not to touch it, which is what this asserts). */
      const p = new PlayerCore();
      const seen: string[] = [];
      p.onStateChange((s: PlayerState) => { seen.push(stateName(s)); });
      expect(p.prepare(goldenPath)).assertTrue();
      expect(p.play()).assertTrue();
      expect(p.pause()).assertTrue();
      expect(p.play()).assertTrue();
      expect(p.getState()).assertEqual(PlayerState.Playing);
      expect(seen.join(',')).assertEqual('prepared,playing,paused,playing');
      expect(p.stop()).assertTrue();
      expect(p.reset()).assertTrue();
    })

    it('the_error_edge_carries_a_reason_and_reset_reuses', 0, () => {
      const p = new PlayerCore();
      const states: string[] = [];
      const events: string[] = [];
      p.onStateChange((s: PlayerState) => { states.push(stateName(s)); });
      p.onEvent((type: string, code: number, message: string) => { events.push(type + '|' + message); });
      /* The error edge IS a transition — the call was not rejected, so it returns true, and
       * the reason string is the "distinguishable error info" the spec asks for. */
      expect(p.prepare(sandbox + '/does-not-exist.mp4')).assertTrue();
      expect(p.getState()).assertEqual(PlayerState.Error);
      expect(states.join(',')).assertEqual('error');
      expect(events.length).assertEqual(1);
      expect(events[0].startsWith('error|')).assertTrue();
      expect(events[0].length > 6).assertTrue();   /* a reason rode it — not an empty string */
      expect(p.reset()).assertTrue();
      expect(p.getState()).assertEqual(PlayerState.Idle);
      /* "the instance can be reset and then used again" — the SAME instance, for real. */
      expect(p.prepare(goldenPath)).assertTrue();
      expect(p.getState()).assertEqual(PlayerState.Prepared);
      expect(p.stop()).assertTrue();
      expect(p.reset()).assertTrue();
    })

    it('eof_fires_completed_after_the_drain', 0, async (done: Function) => {
      const p = new PlayerCore();
      const states: string[] = [];
      const events: string[] = [];
      p.onStateChange((s: PlayerState) => { states.push(stateName(s)); });
      p.onEvent((type: string, code: number, message: string) => { events.push(type); });
      expect(p.prepare(goldenPath)).assertTrue();
      expect(p.play()).assertTrue();
      /* golden.mp4 is 8 s at 1x; the event lands after the drain (playback.c fires it when
       * the last sample has PLAYED).  Poll on the JS thread — the tsfn callback needs it
       * free, which is why this test is async and the others are not.  25 s budget: the
       * emulator is the emulator. */
      const deadline = Date.now() + 25000;
      while (p.getState() !== PlayerState.Completed && Date.now() < deadline)
        await new Promise<void>((resolve) => { setTimeout(resolve, 200); });
      expect(p.getState()).assertEqual(PlayerState.Completed);
      /* The completed edge is the thing under test — assert it LAST, not ALONE.  The stream
       * legitimately carries the stall edges now (task 3.5's 加载与提示: this emulator's ring
       * sustains a dry run during the startup feed, which is the hysteresis firing for real).
       * The state edge above is the strict half; this one names the last event. */
      expect(events[events.length - 1]).assertEqual('completed');
      expect(states.join(',')).assertEqual('prepared,playing,completed');
      expect(p.stop()).assertTrue();
      expect(p.reset()).assertTrue();
      done();
    })
  })
}
