/*
 * Task 3.2's tests — the ui-layer spec's 手势控制 scenarios, run against GestureModel (the
 * pure logic; GestureLayer.ets states why the logic lives one floor below the pixels).  The
 * scenarios verbatim, one test each:
 *   左右滑动 seek        — progress moves BY THE SWEEP AMOUNT, feedback shown during.
 *   上下滑动调音量        — right half, volume changes with the swipe, feedback shown, and
 *                          松手即生效 — so the test asserts the commit lands on release, not
 *                          on drag.  That phrase is the thing under test.
 *   触发条件门否决手势     — a veto on one gesture: it does not fire, the others do.
 *   锁定后手势失效 (锁屏)  — locked swipe: progress unchanged, lock feedback shown.
 * Plus 双击 — the requirement names it (the task line lists it), so the delegate gets a test.
 *
 * The verbs are spies: the test wires its own GestureVerbs and records what the model calls.
 * The @Component's gesture wiring itself is verified by the automated gesture-injection test
 * in the entry module's ohosTest (the task's 含自动化手势注入测试 line).
 */
import { describe, it, expect } from '@ohos/hypium';
import { GestureModel } from '../../../../Index';
import { GestureVerbs } from '../../../../Index';

/* player-ui-design 4.3 needs the clock: the confirmation toast auto-fades on the model's own
 * ~1 s timer, so the test settles past it (same local helper every other test file carries). */
function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

export default function gestureLayerTest() {
  describe('GestureLayer', () => {
    it('swipe_moves_progress_by_the_swipe_amount', 0, () => {
      const seeks: number[] = [];
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      m.setStatus(0, 10000000);
      /* Full width = full duration (the model's stated mapping); half width = half of it. */
      const fb = m.swipeHorizontal(540, 1080);
      expect(seeks.length).assertEqual(0);             /* the drag previews — no seek yet */
      m.release();
      expect(seeks.length).assertEqual(1);             /* 松手即生效: ONE seek at the preview */
      expect(seeks[0]).assertEqual(5000000);
      expect(fb.indexOf('seek') >= 0).assertTrue();   /* 过程中显示进度反馈 */
      /* And back: from 5 s, a half-width left swipe lands on 0. */
      m.setStatus(5000000, 10000000);
      m.swipeHorizontal(-540, 1080);
      m.release();
      expect(seeks.length).assertEqual(2);
      expect(seeks[1]).assertEqual(0);
    })

    it('right_half_vertical_swipe_commits_volume_on_release', 0, () => {
      const vols: number[] = [];
      const m = new GestureModel({
        seekTo: (_t: number) => {},
        setVolume: (v: number) => { vols.push(v); }, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      /* Finger moves DOWN half the height = volume down half.  The drag PREVIEWs: the verb
       * must not have fired yet — 松手即生效 says the commit is the release's. */
      const fb = m.dragVertical(600, 1200, 'right');
      expect(fb.indexOf('volume') >= 0).assertTrue();  /* 显示反馈 */
      expect(vols.length).assertEqual(0);              /* not yet */
      m.release();
      expect(vols.length).assertEqual(1);              /* 松手即生效 */
      expect(vols[0]).assertEqual(0.5);
      expect(m.volume).assertEqual(0.5);
    })

    it('gate_veto_stops_that_gesture_and_leaves_the_others', 0, () => {
      const calls: string[] = [];
      const m = new GestureModel({
        seekTo: (_t: number) => { calls.push('seek'); },
        setVolume: (_v: number) => { calls.push('volume'); },
        setBrightness: (_l: number) => { calls.push('brightness'); },
        panelTap: () => { calls.push('tap'); }, doubleTap: () => { calls.push('doubleTap'); },
      } as GestureVerbs);
      m.setStatus(0, 10000000);
      m.setGate((g: string) => g !== 'volume');        /* the host vetoes volume only */
      m.dragVertical(600, 1200, 'right');
      m.release();                                     /* a release with nothing previewed
                                                        * must not fire the vetoed verb */
      expect(calls.length).assertEqual(0);             /* 该手势不生效 */
      m.dragVertical(-600, 1200, 'left');              /* brightness: not vetoed, commits live */
      m.swipeHorizontal(540, 1080);                   /* seek: not vetoed */
      m.release();                                     /* its commit lands on the release */
      m.tap();                                        /* tap: not vetoed */
      m.doubleTap();                                  /* doubleTap: not vetoed */
      expect(calls.join(',')).assertEqual('brightness,seek,tap,doubleTap');  /* 其余手势不受影响 */
    })

    it('locked_swipe_does_not_move_progress_and_shows_lock_feedback', 0, () => {
      const seeks: number[] = [];
      const taps: number[] = [];
      const m = new GestureModel({
        seekTo: (_t: number) => { seeks.push(1); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => { taps.push(1); }, doubleTap: () => {},
      } as GestureVerbs);
      m.setStatus(3000000, 10000000);
      m.lock();
      const fb = m.swipeHorizontal(540, 1080);
      expect(seeks.length).assertEqual(0);             /* 播放进度不变 */
      expect(fb).assertEqual('locked');                /* 界面显示锁定状态反馈 */
      m.tap();
      expect(taps.length).assertEqual(0);              /* 锁定后…输入失效 — the panel's too */
      m.unlock();
      m.swipeHorizontal(540, 1080);
      m.release();
      expect(seeks.length).assertEqual(1);             /* 仅解锁按钮可用 — and after unlock,
                                                        * everything works again */
    })

    it('double_tap_fires_the_host_delegate', 0, () => {
      let fired = 0;
      const m = new GestureModel({
        seekTo: (_t: number) => {}, setVolume: (_v: number) => {},
        setBrightness: (_l: number) => {}, panelTap: () => {},
        doubleTap: () => { fired++; },
      } as GestureVerbs);
      m.doubleTap();
      expect(fired).assertEqual(1);
    })

    /* refine-player-ux 3.1 — D-ux5's zone double-tap tests. */
    it('zone_double_tap_seeks_back_forward_or_plays_pause', 0, () => {
      const seeks: number[] = [];
      let taps: number = 0;
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => { taps++; },
      } as GestureVerbs);
      m.doubleTapStep = 15;                            /* 双击快进步长, in seconds */
      m.setStatus(30000000, 60000000);                 /* position 30 s, duration 60 s */
      m.doubleTap(100, 900);                           /* left 1/3: 30 - 15 = 15 s */
      expect(seeks[0]).assertEqual(15000000);
      m.doubleTap(800, 900);                           /* right 1/3: 30 + 15 = 45 s */
      expect(seeks[1]).assertEqual(45000000);
      m.doubleTap(450, 900);                           /* center: play/pause, no seek */
      expect(taps).assertEqual(1);
      expect(seeks.length).assertEqual(2);
    })

    it('zone_double_tap_clamps_at_both_ends', 0, () => {
      const seeks: number[] = [];
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      m.setStatus(3000000, 60000000);                  /* position 3 s */
      m.doubleTap(100, 900);                           /* left: 3 - 10 = -7 -> 0 */
      expect(seeks[0]).assertEqual(0);
      m.setStatus(55000000, 60000000);                 /* position 55 s */
      m.doubleTap(800, 900);                           /* right: 55 + 10 = 65 -> 60 s */
      expect(seeks[1]).assertEqual(60000000);
    })

    it('one_double_tap_veto_covers_all_zones_as_one_gesture_name', 0, () => {
      const seeks: number[] = [];
      let taps: number = 0;
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => { taps++; },
      } as GestureVerbs);
      m.setStatus(30000000, 60000000);
      m.setGate((g: string) => g !== 'doubleTap');
      m.doubleTap(100, 900);                           /* left: vetoed */
      m.doubleTap(800, 900);                           /* right: vetoed */
      m.doubleTap(450, 900);                           /* center: vetoed */
      m.doubleTap();                                   /* no position = center: vetoed too */
      expect(seeks.length).assertEqual(0);
      expect(taps).assertEqual(0);
      /* The veto is scoped to the doubleTap name — the rest of the vocabulary is untouched. */
      m.setGate(() => true);
      m.swipeHorizontal(540, 1080);
      m.release();
      expect(seeks.length).assertEqual(1);             /* seek still answers */
    })

    /* refine-player-ux 3.2 — D-ux6's long-press speed.  The spec's per-instance scenario:
     * an instance setting 3x enters 3x on the hold; an instance WITHOUT the override takes
     * the global default (2x — UiSettings' shipped default); the lift restores 1x. */
    it('long_press_enters_the_instance_speed_and_release_restores_1x', 0, () => {
      const speeds: number[] = [];
      const mkModel = (): GestureModel => {
        return new GestureModel({
          seekTo: (_t: number) => {}, setVolume: (_v: number) => {},
          setBrightness: (_l: number) => {}, panelTap: () => {}, doubleTap: () => {},
          setSpeed: (r: number) => { speeds.push(r); },
        } as GestureVerbs);
      };
      const a = mkModel();
      a.longPressSpeed = 3;                            /* the instance override: 3x */
      a.longPress();
      expect(speeds[0]).assertEqual(3);                /* enters 3x on the hold */
      a.longPressEnd();
      expect(speeds[1]).assertEqual(1);                /* 松手恢复 1x */
      const b = mkModel();                             /* no override: the global default */
      b.longPress();
      expect(speeds[2]).assertEqual(2);                /* 2x — the default the mirror carries */
      b.longPressEnd();
      expect(speeds[3]).assertEqual(1);
    })

    it('long_press_veto_and_lock_hold_the_speed_and_never_stray_restore', 0, () => {
      const speeds: number[] = [];
      const m = new GestureModel({
        seekTo: (_t: number) => {}, setVolume: (_v: number) => {},
        setBrightness: (_l: number) => {}, panelTap: () => {}, doubleTap: () => {},
        setSpeed: (r: number) => { speeds.push(r); },
      } as GestureVerbs);
      m.setGate((g: string) => g !== 'longPress');     /* 'longPress' joined the gate's list */
      m.longPress();
      m.longPressEnd();                                /* never boosted -> no stray 1x either */
      expect(speeds.length).assertEqual(0);
      m.setGate(() => true);
      m.lock();
      m.longPress();
      expect(m.feedback).assertEqual('locked');        /* locked = dead, like the rest */
      expect(speeds.length).assertEqual(0);
      m.unlock();
      m.longPress();
      expect(speeds[0]).assertEqual(2);                /* after unlock the vocabulary works */
      m.longPressEnd();
      expect(speeds[1]).assertEqual(1);
    })

    /* refine-player-ux 3.3 — D-ux8's volume denominator.  The component now passes the ACTUAL
     * container height to dragVertical (it used to pass the width/2 midline, so the same
     * finger travel meant different volume on differently-shaped devices).  Pin the semantics
     * here: one full-height drag spans the full volume range, and the denominator ignores
     * the width.  (dy 250 on height 2000 = 0.125 — exactly representable, no float noise.) */
    it('full_height_vertical_drag_spans_full_range_independent_of_width', 0, () => {
      const vols: number[] = [];
      const mkModel = (): GestureModel => {
        return new GestureModel({
          seekTo: (_t: number) => {},
          setVolume: (v: number) => { vols.push(v); },
          setBrightness: (_l: number) => {}, panelTap: () => {}, doubleTap: () => {},
        } as GestureVerbs);
      };
      const m = mkModel();
      /* from the 1.0 start: a full-height drag DOWN reaches 0, UP returns to 1 — the range
       * is spanned by the container's own height, nothing else */
      expect(m.dragVertical(2340, 2340, 'right')).assertEqual('volume 0%');
      m.release();
      expect(vols[0]).assertEqual(0);
      expect(m.dragVertical(-2340, 2340, 'right')).assertEqual('volume 100%');
      m.release();
      expect(vols[1]).assertEqual(1);
      /* Width-independence: the same 250 px drag reads the same volume on a width-800 device
       * and a width-2340 one.  The old midline denominator would have read 0.375 and ~0.786
       * there (250/400 and 250/1170) — two devices, two feels; now both answer 0.875. */
      const a = mkModel();
      a.dragVertical(250, 2000, 'right');
      a.release();
      const b = mkModel();
      b.dragVertical(250, 2000, 'right');
      b.release();
      expect(vols[2]).assertEqual(0.875);
      expect(vols[3]).assertEqual(0.875);
    })

    /* refine-player-ux 3.4 — D-ux5's double-fire mitigation.  The component routes a zone
     * single-tap to activity() (re-arm, NO toggle) so a double-tap seek can't flash the panel;
     * center taps keep tap().  The routing decision is the component's (mirrors 3.3's side
     * detection); the model's half is what activity() owes: re-arm without toggle, lock and
     * gate answered first, and an unwired host keeps suppression-without-re-arm. */
    it('zone_single_tap_re_arms_the_panel_without_toggling_it', 0, () => {
      let tap: number = 0;
      let activity: number = 0;
      const m = new GestureModel({
        seekTo: (_t: number) => {}, setVolume: (_v: number) => {},
        setBrightness: (_l: number) => {}, panelTap: () => { tap++; }, doubleTap: () => {},
        panelActivity: () => { activity++; },
      } as GestureVerbs);
      m.activity();
      expect(activity).assertEqual(1);               /* re-arm fired */
      expect(tap).assertEqual(0);                    /* no toggle — the flash's kill */
      m.tap();
      expect(tap).assertEqual(1);                    /* the center path is untouched */
    })

    it('activity_answers_lock_and_gate_like_tap_does', 0, () => {
      let activity: number = 0;
      const m = new GestureModel({
        seekTo: (_t: number) => {}, setVolume: (_v: number) => {},
        setBrightness: (_l: number) => {}, panelTap: () => {}, doubleTap: () => {},
        panelActivity: () => { activity++; },
      } as GestureVerbs);
      m.lock();
      m.activity();
      expect(activity).assertEqual(0);               /* locked = dead, like the rest */
      expect(m.feedback).assertEqual('locked');
      m.unlock();
      m.setGate((g: string) => g !== 'tap');         /* 'tap' stays the single-tap's gate name */
      m.activity();
      expect(activity).assertEqual(0);               /* vetoed */
      m.setGate(() => true);
      m.activity();
      expect(activity).assertEqual(1);               /* and it works again */
    })

    it('activity_on_an_unwired_host_suppresses_without_re_arming', 0, () => {
      /* A host that never wires panelActivity: the fallback verbs carry no re-arm, so the
       * routed tap suppresses the toggle and re-arms nothing — suppression IS the routing's
       * point; re-arm is a bonus.  The test pins: no throw, and the vocabulary lives on. */
      const m = new GestureModel();
      m.activity();                                   /* unwired: must not throw */
      m.tap();                                        /* the center path still answers */
      expect(m.locked).assertFalse();
    })

    /* player-ui-design 4.1 (D-design7) — the zone double-tap used to fire seekTo and set NO
     * feedback, so the flash was silent.  Now the zone names the step on the side it happened. */
    it('zone_double_tap_flashes_the_step_on_that_side', 0, () => {
      const seeks: number[] = [];
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      m.setStatus(20000000, 30000000);
      m.doubleTap(100, 900);                 /* left zone: x < w/3 */
      expect(m.feedback).assertEqual('⏪ 10 秒');
      expect(seeks[0]).assertEqual(10000000);   /* 20 s − 10 s step */
      m.doubleTap(800, 900);                 /* right zone: x > 2w/3 */
      expect(m.feedback).assertEqual('⏩ 10 秒');
      expect(seeks[1]).assertEqual(30000000);   /* 20 s + 10 s step */
      /* The center still delegates to the host's double-tap (no zone flash). */
      let dbl: number = 0;
      const m2 = new GestureModel({
        seekTo: (_t: number) => {}, setVolume: (_v: number) => {},
        setBrightness: (_l: number) => {}, panelTap: () => {}, doubleTap: () => { dbl++; },
      } as GestureVerbs);
      m2.doubleTap(450, 900);                /* center zone */
      expect(dbl).assertEqual(1);
    })

    /* player-ui-design 4.2 (D-design7) — the 快进中 flag renders from the model's speedBoosted:
     * the hold sets it, the lift clears it. */
    it('long_press_sets_the_speed_flag_and_release_clears_it', 0, () => {
      const speeds: number[] = [];
      const m = new GestureModel({
        seekTo: (_t: number) => {}, setVolume: (_v: number) => {},
        setBrightness: (_l: number) => {}, panelTap: () => {}, doubleTap: () => {},
        setSpeed: (s: number) => { speeds.push(s); },
      } as GestureVerbs);
      expect(m.speedBoosted).assertFalse();
      m.longPress();
      expect(m.speedBoosted).assertTrue();          /* the flag shows while held */
      expect(speeds[0]).assertEqual(m.longPressSpeed);   /* the boost verb fired */
      m.longPressEnd();
      expect(m.speedBoosted).assertFalse();         /* gone on the lift */
      expect(speeds[1]).assertEqual(1.0);           /* restored to normal speed */
    })

    /* player-ui-design 4.3 (D-design7) — the confirmation toast auto-fades after ~1 s with no
     * following gesture; the model owns the timer so the fade is testable, not just visible. */
    it('confirmation_toast_appears_and_auto_fades', 0, async () => {
      const m = new GestureModel({
        seekTo: (_t: number) => {}, setVolume: (_v: number) => {},
        setBrightness: (_l: number) => {}, panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      m.confirm('锁定');
      expect(m.toastText).assertEqual('锁定');        /* the toast appears */
      await settle(1200);
      expect(m.toastText).assertEqual('');            /* auto-faded, no gesture followed */
    })
  })
}
