/*
 * Task 3.2's automated gesture-injection test (the verification line's 含自动化手势注入测试).
 * GestureLayer.test.ets proves the MODEL on the spec's scenarios; this proves the WIRING —
 * that a real injected gesture travels through ArkUI's recognizers into the model's verbs.
 * The stage is the test module's own page (testability/pages), which hosts the GestureLayer
 * with verbs wired to the shared recorder.
 *
 * The injection primitive is uitest through the delegator's shell — the same primitive the
 * unlock triple uses on this emulator, so no new dependency.  Coordinates come from the real
 * display so the halves are the screen's halves, which is what the component measures.
 *
 * It lives in the HAR's test module, not entry's: the gesture layer lives in the HAR (D1),
 * and the harness here is the one already proven green.
 */
import { describe, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { display } from '@kit.ArkUI';
import { recorder, resetRecorder } from '../shared/InjectionRecorder';

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

/* The Promise form the typings carry (AbilityDelegator.d.ts:583); the gesture lands on the
 * UI thread AFTER the shell command reports, hence the settle. */
async function inject(cmd: string): Promise<void> {
  const d = abilityDelegatorRegistry.getAbilityDelegator();
  const r = await d.executeShellCommand(cmd);
  if (r.exitCode !== 0)                          /* the typings' names: exitCode/stdResult */
    throw new Error('uitest exit ' + r.exitCode + ': ' + r.stdResult);
  await settle(800);
}

function screen(): display.Display {
  return display.getDefaultDisplaySync();
}

export default function gestureInjectionTest() {
  describe('GestureInjection', () => {
    it('injected_swipe_right_fires_seek_forward', 0, async () => {
      resetRecorder();
      const d = screen();
      const cy = Math.round(d.height / 2);
      await inject('uitest uiInput swipe ' + Math.round(d.width * 0.3) + ' ' + cy + ' ' +
                   Math.round(d.width * 0.7) + ' ' + cy + ' 600');
      expect(recorder.seek.length).assertEqual(1);
      expect(recorder.seek[0] > 0).assertTrue();      /* forward from position 0 */
    })

    it('injected_swipe_left_fires_seek_backward', 0, async () => {
      resetRecorder();
      const d = screen();
      const cy = Math.round(d.height / 2);
      /* The model sits at 0 after the previous test's seek — a left swipe clamps to 0, so
       * start from the middle: the page set duration 10 s; the previous test's verb fired
       * but the model's position never moved (the recorder is the only sink).  So this test
       * asserts the SIGN through the feedback path instead: from 0, a left swipe would land
       * below 0 and clamp — the verb still fires with 0.  What proves direction is that the
       * target is NOT the same as the forward test's: forward landed at ~4 s, this lands at 0. */
      await inject('uitest uiInput swipe ' + Math.round(d.width * 0.7) + ' ' + cy + ' ' +
                   Math.round(d.width * 0.3) + ' ' + cy + ' 600');
      expect(recorder.seek.length).assertEqual(1);
      expect(recorder.seek[0]).assertEqual(0);        /* clamped — the backward direction */
    })

    it('injected_vertical_swipe_right_half_fires_volume_on_release', 0, async () => {
      resetRecorder();
      const d = screen();
      const x = Math.round(d.width * 0.75);           /* the RIGHT half — the volume side */
      await inject('uitest uiInput swipe ' + x + ' ' + Math.round(d.height * 0.4) + ' ' +
                   x + ' ' + Math.round(d.height * 0.7) + ' 600');
      /* Down = quieter; the commit is the release's (松手即生效), and the swipe's end IS the
       * release, so the verb has fired by the time the settle is done. */
      expect(recorder.volume.length).assertEqual(1);
      expect(recorder.volume[0] < 1).assertTrue();
    })

    it('injected_vertical_swipe_left_half_fires_brightness', 0, async () => {
      resetRecorder();
      const d = screen();
      const x = Math.round(d.width * 0.25);           /* the LEFT half — the brightness side */
      await inject('uitest uiInput swipe ' + x + ' ' + Math.round(d.height * 0.4) + ' ' +
                   x + ' ' + Math.round(d.height * 0.7) + ' 600');
      expect(recorder.brightness.length).assertEqual(1);
      expect(recorder.volume.length).assertEqual(0);  /* the halves stay separate — the spec's
                                                         * 左亮度右音量 split, through the wiring */
    })

    it('injected_click_fires_panel_tap', 0, async () => {
      resetRecorder();
      const d = screen();
      await inject('uitest uiInput click ' + Math.round(d.width / 2) + ' ' + Math.round(d.height / 2));
      expect(recorder.taps).assertEqual(1);
    })

    it('injected_double_click_fires_double_tap', 0, async () => {
      resetRecorder();
      const d = screen();
      await inject('uitest uiInput doubleClick ' + Math.round(d.width / 2) + ' ' + Math.round(d.height / 2));
      expect(recorder.doubleTaps).assertEqual(1);
    })

    /* refine-player-ux 3.4 (D-ux5's double-fire mitigation) — the device-side answer.  The
     * component routes a zone single-tap to model.activity() (re-arm, no toggle); these two
     * tests pin the wiring: a zone double-click still seeks WITHOUT the single-tap path
     * toggling the panel, and a zone single-click alone never toggles it.  The panelActivity
     * counter answers the framework question for the ledger: did ArkUI deliver the single-tap
     * path under a double-click at all (if so, panelActivity > 0 — with taps staying 0). */
    it('injected_zone_double_click_seeks_without_panel_flash', 0, async () => {
      resetRecorder();
      const d = screen();
      await inject('uitest uiInput doubleClick ' + Math.round(d.width * 0.9) + ' ' +
                   Math.round(d.height / 2));
      expect(recorder.seek.length).assertEqual(1);       /* the zone double-tap still recognized:
                                                          * it SOUGHT (right zone: forward) */
      expect(recorder.doubleTaps).assertEqual(0);        /* the zone path goes through seekTo,
                                                          * NOT the center double-tap delegate */
      expect(recorder.taps).assertEqual(0);              /* NO panel flash — the routing's point */
      /* The ledger's framework probe: did ArkUI deliver the single-tap path under the
       * double-click at all?  panelActivity > 0 would say yes (the routing absorbed it —
       * taps still 0); 0 says the priority recognizer suppressed it entirely.  Either way
       * the seek landed and the panel did not flash; the probe records WHICH branch. */
      expect(recorder.panelActivity).assertEqual(0);
    })

    it('injected_zone_single_click_never_toggles_panel', 0, async () => {
      resetRecorder();
      const d = screen();
      await inject('uitest uiInput click ' + Math.round(d.width * 0.9) + ' ' +
                   Math.round(d.height / 2));
      expect(recorder.taps).assertEqual(0);            /* zone single-tap -> activity, not tap */
    })

    /* refine-player-ux 5.3 (D-ux9) — the standing overlay lesson, automated.  The side bars sit
     * exactly where the next gesture lands (the injection test found this with the centered
     * label), so an overlay without HitTestMode.None eats the click that follows it.  Show the
     * volume bar (right-edge swipe), then click THROUGH its strip: the single-tap path must
     * still be delivered (panelActivity > 0, taps 0 — the zone routing), which it is not if the
     * bar swallowed the touch. */
    it('volume_overlay_does_not_eat_the_next_click', 0, async () => {
      resetRecorder();
      const d = screen();
      expect(d.densityPixels > 1 && d.densityPixels < 6 ? '' : 'densityPixels off scale: ' + d.densityPixels)
        .assertEqual('');                               /* guards a vacuous pass below */
      const x = Math.round(d.width * 0.75);
      await inject('uitest uiInput swipe ' + x + ' ' + Math.round(d.height * 0.4) + ' ' +
                   x + ' ' + Math.round(d.height * 0.7) + ' 600');
      /* the bar's strip: compWidth-76 vp from the right edge, ~20 vp wide; click its middle */
      const bx = Math.round(d.width - 66 * d.densityPixels);
      const by = Math.round(d.height / 2);
      await inject('uitest uiInput click ' + bx + ' ' + by);
      expect(recorder.panelActivity > 0 ? '' : `the volume overlay ate the click (panelActivity=0, taps=${recorder.taps})`)
        .assertEqual('');
      expect(recorder.taps).assertEqual(0);            /* zone single-tap -> activity, not toggle */
    })
  })
}
