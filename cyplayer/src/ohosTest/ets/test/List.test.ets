import stateMachineTest from './StateMachine.test';
import ffmainTest from './FfMain.test';
import claritySwitchTest from './ClaritySwitch.test';
import controlPanelTest from './ControlPanel.test';
import panelStickyTest from './PanelSticky.test';
import gestureLayerTest from './GestureLayer.test';
import seekPreviewTest from './SeekPreview.test';
import gestureInjectionTest from './GestureInjection.test';
import menuPanelTest from './MenuPanel.test';
import breakpointTest from './Breakpoint.test';
import uiSettingsTest from './UiSettings.test';
import styleIconTest from './StyleIcon.test';
import timeFormatTest from './TimeFormat.test';
import subtitlesTest from './Subtitles.test';
import listSceneTest from './ListScene.test';
import rssTiersTest from './RssTiers.test';
import visibilityTest from './Visibility.test';
import multiInstanceTest from './MultiInstance.test';
import concurrencyTest from './Concurrency.test';
import kernelATest from './KernelA.test';
import settingsTest from './Settings.test';
import abilityTest from './Ability.test';
import publicSurfaceTest from './PublicSurface.test';
import kernelRegistryTest from './KernelRegistry.test';

/* split-cyffmpeg-engine (task 4.2): the native-heavy suites moved to the engine module's
 * ohosTest (cyffmpeg) — golden demux/decode, hw probe/decode, codec ladder, render probe,
 * audio spike/track, screenshot, subtitle golden, protocol regression.  What stays here is
 * the state/UI half: the state machine, the panel, gestures, visibility, breakpoints, the
 * settings model, the kernel registry, and the promise surface. */

export default function testsuite() {
  // The placeholder runs first on purpose: if the golden suite fails to even load the
  // .so, this one still reports, and "the harness works, the golden is wrong" is a
  // different diagnosis from "nothing in this module runs".
  abilityTest();
  /* The promise surface (sdk-consumer review): pure, fast, touches no native instance — it
   * reads the module namespace and names what a consumer may call. */
  publicSurfaceTest();
  // Task 2.7: the state machine owns native alone (single instance until 4.1), so it runs
  // after the probes and before Settings — Settings is last because it MOVES the global
  // defaults, and a suite that mutates module state gets to be the last one to run.
  stateMachineTest();
  // Task 2.8 owns native alone too (the command entry is process-wide; the stress test
  // keeps a live playback across its grabs).  It runs before Settings for the same reason
  // the state machine does — nothing else may hold native while it walks the lifecycle.
  ffmainTest();
  // Task 3.3's clarity switch (the ArkTS orchestration over the existing verbs — the position
  // is the thing that survives).  Its sibling, the track switch, moved to the engine module.
  claritySwitchTest();
  // Task 3.1's panel logic is pure ArkTS (ControlPanel.ets's split) — no native, no rendering.
  controlPanelTest();
  // refine-player-ux 4.1 (D-ux4): the pause-sticky panel scenarios — pure PanelModel logic,
  // same placement rule as the panel's: before Settings gets to be last, and before
  // UiSettings.test can move the global default these tests read at construction.
  panelStickyTest();
  // Task 3.2's gesture logic is pure ArkTS too (GestureLayer.ets's split) — same placement
  // rule as the panel's: before Settings, which gets to be last.
  gestureLayerTest();
  // refine-player-ux 2.2: the seek-preview shape (D-ux3) — pure, no native, same placement
  // rule as the layer above: before Settings gets to be last.
  seekPreviewTest();
  // The injection test drives the test module's own page (the stage the GestureLayer hosts) —
  // it needs the UI up, so it runs with the other UI tests, before Settings gets to be last.
  gestureInjectionTest();
  // Task 3.3's menu model is pure too (MenuPanel.ets's split) — the spec's data-driven
  // scenarios run against it; the component is thin rendering over the same model.
  menuPanelTest();
  // Task 3.4's breakpoint model is pure (Breakpoint.ets imports nothing) — the four form factors
  // and the overflow contract run there; the last two tests drive the REAL window (resize and
  // the orientation API) and restore it, so they run last-but-one, before Settings gets to be
  // last.
  breakpointTest();
  // Task 3.5's customization surface is pure (UiSettings.ets imports nothing) — the defaults
  // contract, the resolve, D8-on-strings, the gesture switch and the loading model run here.
  // It moves one global (iconPlay) and puts it back; Settings still gets to be last.
  uiSettingsTest();
  // player-ui-polish 1.4: the icon convention's pure half (branch + mapping coverage) — pure,
  // no native, same placement rule: before Settings gets to be last.
  styleIconTest();
  // refine-player-ux 2.1: the pure time formatter (TimeFormat.ets imports nothing) — same
  // placement rule as the panel's: pure, no native, before Settings gets to be last.
  timeFormatTest();
  // Task 3.6's display end: the model's half is pure, the live half owns native alone (the
  // single-instance rule — it owns it the moment it prepares, and releases on stop).
  subtitlesTest();
  // Task 4.1's list stage: the page hosts the LazyForEach, the test scrolls 100 cycles and
  // checks the counters.  It runs last-but-one (the long one), before Settings gets to be last.
  // Task 1.2's tier instrument runs just before it: same stage, same fixture, but it needs the
  // stage QUIET (its per-cycle deltas are smaller than the scroll churn), and it must not run
  // after the list test has warmed the allocator.
  rssTiersTest();
  listSceneTest();
  // Task 4.2's visibility model is pure (VisibilityModel.ets imports nothing) — the spec's
  // enter / edge-no-repeat / nested-intersection scenarios run here; Settings still gets to
  // be last.
  visibilityTest();
  // Task 4.2's device scenarios — the test is the integrator on the page's test surfaces (the
  // pure half is Visibility.test above).  Settings still gets to be last.
  multiInstanceTest();
  // Task 4.4: the concurrency ladder (1..3 — the emulator's honest range) + the declared cap's
  // mechanism (fill the registry, the 9th create refuses cleanly).  Settings still gets to be
  // last.
  concurrencyTest();
  // Task 5.1: the unified control surface — one code path (the PlayerKernel interface) drives
  // both kernels on the same local source; the observed sequences must match.
  kernelATest();
  /* Task 3.4's kernel registry (pure, but it REGISTERS 'ffmpeg' process-wide — it runs late so
   * nothing that resolves a kernel earlier in the suite sees the registration). */
  kernelRegistryTest();
  settingsTest();
}
