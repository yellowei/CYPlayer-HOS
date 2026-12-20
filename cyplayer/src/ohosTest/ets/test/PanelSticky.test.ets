/*
 * Task 4.1 (D-ux4)'s tests — the pause-sticky panel scenarios, run against PanelModel (the
 * pure logic; ControlPanel.ets states the split).  The scenarios verbatim, one test each:
 *   暂停期间面板不自动隐藏 — paused + visible + timeout reached: stays shown.  Two shapes:
 *     the pause cancels a hide already scheduled during playback, and arm()/activity() while
 *     paused schedule nothing at all.
 *   恢复播放后超时规则重新生效 — resume does not arm (no countdown starts under a watching
 *     user); the NEXT activity() re-arms, and the timeout hides again.
 *   The design's risk (design.md, D-ux4): locked→paused→resumed — lock's panel suppression and
 *     pause-sticky must not wedge the timer; after the sequence, activity() re-arms and hides.
 * Plus the switch's OFF branch: 暂停期间面板不自动隐藏开关 off restores the pre-4.1 behavior.
 * Plus 4.2's lock half: locked panel suppression — lock kills a pending hide and arm() is gated
 * while locked (the unlock button cannot time away); unlock does not arm, the next activity re-arms.
 *
 * Pure and fast: every test uses a short timeout (100 ms) and a 5x settle margin, so the class
 * runs in ~2 s.  Placement: registered right after ControlPanel.test — pure, no native, before
 * Settings gets to be last, and before UiSettings.test can move the global default these tests
 * read at construction.
 */
import { describe, it, expect } from '@ohos/hypium';
import { PanelModel, GestureModel, GestureVerbs } from '../../../../Index';

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

const TIMEOUT_MS = 100;      /* the timer under test — short so the class stays fast */
const SETTLE_MS = 500;       /* 5x the timeout: the hide has fired if it was going to */

export default function panelStickyTest() {
  describe('PanelSticky', () => {
    it('pause_cancels_a_hide_scheduled_during_play', 0, async () => {
      const m = new PanelModel(TIMEOUT_MS);
      m.show();                    /* arms the hide timer, as any show does */
      m.setPlaying(false);         /* pause lands mid-countdown */
      await settle(SETTLE_MS);     /* 5x the timeout — the hide would have fired */
      expect(m.visible).assertTrue();   /* 暂停期间面板不自动隐藏 */
      m.dispose();
    })

    it('activity_while_paused_schedules_no_hide', 0, async () => {
      const m = new PanelModel(TIMEOUT_MS);
      m.setPlaying(false);         /* paused from the start */
      m.show();                    /* arm() must not schedule — sticky answers the arm */
      m.activity();                /* interactions while paused also schedule nothing */
      await settle(SETTLE_MS);
      expect(m.visible).assertTrue();
      m.dispose();
    })

    it('resume_does_not_arm_but_the_next_activity_re_arms_and_hides', 0, async () => {
      const m = new PanelModel(TIMEOUT_MS);
      m.show();
      m.setPlaying(false);
      await settle(SETTLE_MS);
      expect(m.visible).assertTrue();
      m.setPlaying(true);          /* resume */
      await settle(SETTLE_MS);
      expect(m.visible).assertTrue();   /* resume alone arms nothing — no countdown starts */
      m.activity();                /* the next interaction re-arms */
      await settle(SETTLE_MS);
      expect(m.visible).assertFalse();  /* 恢复播放后超时规则重新生效 */
      m.dispose();
    })

    it('sticky_off_hides_while_paused_like_before_4_1', 0, async () => {
      /* The switch key off: the panel auto-hides even while paused — the pre-4.1 behavior,
       * now a host's choice. */
      const m = new PanelModel(TIMEOUT_MS, false);
      m.show();
      m.setPlaying(false);
      await settle(SETTLE_MS);
      expect(m.visible).assertFalse();
      m.dispose();
    })

    it('locked_then_paused_then_resumed_the_timer_re_arms_after_activity', 0, async () => {
      /* The design's risk sequence, verbatim: lock, then pause, then resume.  Lock lives in
       * GestureModel (panel-input suppression), pause-sticky in PanelModel — the risk is the
       * two wedging the timer together; this proves they do not: after the sequence,
       * activity() re-arms and the timeout hides again. */
      const m = new PanelModel(TIMEOUT_MS);
      const gm = new GestureModel({
        seekTo: (_t: number) => {}, setVolume: (_v: number) => {},
        setBrightness: (_l: number) => {}, panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      gm.lock();                   /* lock engages first */
      m.show();
      m.setPlaying(false);         /* then pause — sticky holds the panel */
      await settle(SETTLE_MS);     /* 5x the timeout: a plain timer would have hidden twice */
      expect(m.visible).assertTrue();   /* locked + paused: still shown */
      m.setPlaying(true);          /* resume */
      gm.unlock();
      m.activity();                /* the next interaction re-arms */
      await settle(SETTLE_MS);
      expect(m.visible).assertFalse();  /* re-armed and fired — no wedge */
      m.dispose();
    })

    it('locking_hides_the_overlay_and_unlocking_restores_it', 0, async () => {
      /* player-ui-design 2.4 (D-design5), on top of 4.2 (D-ux4's lock half): locking now HIDES
       * the overlay (setVisible(false)) instead of only cancelling the pending hide — the unlock
       * pill (gated on the lock, not on `visible`) is the one live control, and the tap target's
       * locked guard keeps taps from revealing the overlay.  Unlocking RESTORES: show() brings
       * the overlay back and re-arms, and the normal timeout rule takes over again. */
      const m = new PanelModel(TIMEOUT_MS);
      m.show();                    /* arms the hide timer */
      expect(m.visible).assertTrue();
      m.setLocked(true);           /* lock lands mid-countdown — the overlay hides */
      expect(m.visible).assertFalse();          /* 锁定后全隐藏 */
      await settle(SETTLE_MS);     /* 5x the timeout: nothing re-shows it while locked */
      expect(m.visible).assertFalse();
      m.activity();                /* interactions while locked schedule nothing (and the tap
                                    * target's locked guard keeps taps from revealing it) */
      await settle(SETTLE_MS);
      expect(m.visible).assertFalse();
      m.setLocked(false);          /* unlock — show() returns the overlay and re-arms */
      expect(m.visible).assertTrue();           /* 解锁恢复 */
      m.activity();                /* the next interaction re-arms */
      await settle(SETTLE_MS);
      expect(m.visible).assertFalse();  /* the normal timeout rule resumes */
      m.dispose();
    })
  })
}