/*
 * Task 3.4's test — the ui-layer spec's 响应式布局 requirement (D11's breakpoint system).
 *
 * The split decides what runs where: the tier table, the per-tier parameters, the overflow
 * contract and the rotation mapping are the PURE model (Breakpoint.ets imports nothing), so
 * the first five tests drive them directly — including the four form factors the task names
 * (phone -> sm, foldable OPEN -> md, tablet -> lg, 2in1 -> xl), which this emulator cannot
 * physically be: the model answers for those tiers, the emulator answers for the mechanism.
 *
 * The mechanism test is the last one, and it rides the stage the gesture-injection test built:
 * the test page drives the library's tracker from its own window's size events and reports
 * every tier move through the shared recorder; the test drives the page's corner marker through
 * uitest.  (The page owns the window event's single callback slot — measured 2026-10-29, a
 * second on() for the same event on the same instance replaces the first — so the page registers
 * the one listener and does both jobs; the library's own wiring, attachBreakpoint, is the
 * components' route and rides with them in the demo.)  A single click on the marker flips the
 * window orientation (the D11 verb — the spec's 横竖屏切换 scenario), and the test asserts the
 * tier move and the layout follow in both directions.  The resize half of the 窗口尺寸变化 path
 * is MEASURED dead on this emulator: the phone-form window server refuses resize() with
 * "CheckAndModifyWindowRect failed" (2026-10-29) — and that is the same answer class as the
 * emulator's other physical limits (the codec inventory, the fold hardware).  It costs the
 * mechanism nothing: rotation IS a window size change, and the event that reflowed for it is the
 * one resize would use.  The test code never touches the window itself — measured 2026-10-29,
 * from the test side this app has no window (getLastWindow answers "Top window or main window is
 * not created"); the page owns the window, so the page does the window work.  The marker's
 * physical position is reported through the recorder too — it moves with the window, so the test
 * reads it fresh before every injection.  The window is restored when the test finishes.
 *
 * The overflow contract is arithmetic, not a screenshot (the model's header states why): the
 * control row — four buttons, gaps, padding — must fit at each named form factor's tier
 * MINIMUM, and the menu's width must not exceed the container.  xs is checked at its top, not
 * its bottom: a watch-sized window is the guide's xs case and the panels are not the watch UI.
 */
import { describe, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { display } from '@kit.ArkUI';
import { BreakpointTracker, breakpointForWidth, layoutFor, controlRowMinWidthVp,
  BreakpointTier, LayoutPanel } from '../../../../Index';
import { recorder, resetRecorder } from '../shared/InjectionRecorder';

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

/* The injection primitive, same as GestureInjection.test.ets's (the typings' field names are
 * exitCode/stdResult). */
async function inject(cmd: string): Promise<void> {
  const d = abilityDelegatorRegistry.getAbilityDelegator();
  const r = await d.executeShellCommand(cmd);
  if (r.exitCode !== 0)
    throw new Error('uitest exit ' + r.exitCode + ': ' + r.stdResult);
  await settle(800);
}

async function waitForTier(tier: string, ms: number): Promise<boolean> {
  const t0 = Date.now();
  while (Date.now() - t0 < ms) {
    if (recorder.bpTiers.length > 0 &&
        recorder.bpTiers[recorder.bpTiers.length - 1] === tier)
      return true;
    await settle(200);
  }
  return false;
}

export default function breakpointTest() {
  describe('Breakpoint', () => {
    /* The four form factors, at widths each one actually reports (vp): a phone portrait ~393,
     * a foldable OPEN ~800, a tablet ~1024, a 2in1 ~1440+.  Each tier's layout is the table's;
     * the reflow that matters is the SHAPE change: sheet -> side panel from md up, bigger
     * targets and insets as the screen grows. */
    it('the_four_form_factors_get_their_layouts', 0, () => {
      const phone = layoutFor(breakpointForWidth(393));      /* sm */
      const foldOpen = layoutFor(breakpointForWidth(800));   /* md */
      const tablet = layoutFor(breakpointForWidth(1024));    /* lg */
      const twoInOne = layoutFor(breakpointForWidth(1500));  /* xl */
      expect(phone.tier).assertEqual('sm');
      expect(foldOpen.tier).assertEqual('md');
      expect(tablet.tier).assertEqual('lg');
      expect(twoInOne.tier).assertEqual('xl');
      expect(phone.menuSidePanel).assertFalse();             /* the sheet it has always been */
      expect(foldOpen.menuSidePanel).assertTrue();
      expect(twoInOne.menuSidePanel).assertTrue();
      expect(foldOpen.buttonSizeVp > phone.buttonSizeVp).assertTrue();
      expect(twoInOne.hPaddingVp > phone.hPaddingVp).assertTrue();
      expect(twoInOne.maxContentWidthVp > 0).assertTrue();   /* the 2in1 content cap binds */
    })

    it('the_tier_boundaries_are_the_system_table', 0, () => {
      expect(breakpointForWidth(319)).assertEqual('xs');
      expect(breakpointForWidth(320)).assertEqual('sm');
      expect(breakpointForWidth(599)).assertEqual('sm');
      expect(breakpointForWidth(600)).assertEqual('md');
      expect(breakpointForWidth(839)).assertEqual('md');
      expect(breakpointForWidth(840)).assertEqual('lg');
      expect(breakpointForWidth(1439)).assertEqual('lg');
      expect(breakpointForWidth(1440)).assertEqual('xl');
    })

    /* 无溢出截断, as arithmetic: the control row (back + title + more + screenshot +
     * fullscreen = four buttons, three gaps, padding on both edges) fits at each named form
     * factor's tier minimum; the menu's width never exceeds the container. */
    it('no_overflow_at_any_tiers_minimum', 0, () => {
      const tiers: BreakpointTier[] = ['xs', 'sm', 'md', 'lg', 'xl'];
      const mins: number[] = [319, 320, 600, 840, 1440];    /* xs checked at its top — see header */
      for (let i = 0; i < tiers.length; i++) {
        const l = layoutFor(tiers[i]);
        expect(controlRowMinWidthVp(l, 4) <= mins[i]).assertTrue();
        if (l.menuSidePanel)
          expect(l.menuWidthVp <= mins[i]).assertTrue();
      }
    })

    /* 旋转即时重排, the pure half: a phone's portrait width and its landscape width are the
     * same device's two window sizes — the tier moves and the layout follows in one step.
     * (A phone's landscape width, ~852 vp, is already past the lg boundary — the system table
     * says so, and the table is the contract.) */
    it('rotation_across_a_boundary_reflows_the_layout', 0, () => {
      const t = new BreakpointTracker();
      let fires = 0;
      t.onTierChange = (tier: BreakpointTier, l: LayoutPanel) => { fires++; };
      t.setWidth(393);                                   /* portrait: sm (the tracker's start) */
      expect(fires).assertEqual(0);                      /* no move, no reflow event */
      t.setWidth(852);                                   /* landscape: sm -> lg, one move */
      expect(fires).assertEqual(1);
      expect(t.tier).assertEqual('lg');
      expect(t.layout.menuSidePanel).assertTrue();
      expect(t.layout.buttonSizeVp).assertEqual(48);
    })

    it('the_tracker_fires_only_on_tier_moves', 0, () => {
      const t = new BreakpointTracker();
      let fires = 0;
      t.onTierChange = (tier: BreakpointTier, l: LayoutPanel) => { fires++; };
      t.setWidth(400);                                   /* inside sm — nothing to reflow */
      expect(fires).assertEqual(0);
      t.setWidth(650);                                   /* sm -> md */
      expect(fires).assertEqual(1);
      t.setWidth(700);                                   /* inside md */
      expect(fires).assertEqual(1);
      t.setWidth(1500);                                  /* md -> xl */
      expect(fires).assertEqual(2);
      expect(t.layout.tier).assertEqual('xl');           /* field-for-field: hypium's assertEqual
                                                          * on objects is identity, not deep */
      expect(t.layout.menuWidthVp).assertEqual(480);
    })

    /* ---- the mechanism on the real window, through the page stage (see the header) ---- */

    it('the_page_stage_reflows_on_rotation', 0, async () => {
      const disp = display.getDefaultDisplaySync();
      const density = disp.densityPixels;
      expect(disp.width < disp.height).assertTrue();     /* the stage starts portrait */
      resetRecorder();
      await settle(1500);                                /* the page's window handle has landed */
      expect(recorder.bpTiers.length).assertEqual(0);    /* the seed did not move the tier */
      expect(recorder.bpMarker.x > 0 && recorder.bpMarker.y > 0).assertTrue();
      const portraitTier = breakpointForWidth(disp.width / density);
      const landscapeTier = breakpointForWidth(disp.height / density);
      expect(landscapeTier !== portraitTier).assertTrue();
      /* The marker's physical center comes from the page (it moves with the window — rotation
       * swaps it), read fresh before every injection. */
      await inject('uitest uiInput click ' + recorder.bpMarker.x + ' ' + recorder.bpMarker.y);
      expect(await waitForTier(landscapeTier, 3000)).assertTrue();  /* 横竖屏切换, 即时重排 */
      await inject('uitest uiInput click ' + recorder.bpMarker.x + ' ' + recorder.bpMarker.y);
      expect(await waitForTier(portraitTier, 3000)).assertTrue();   /* restored for what follows */
    })
  })
}
