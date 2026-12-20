/*
 * The test module's page — the Hello World scaffold, repurposed as the gesture-injection
 * test's stage (task 3.2): it hosts the HAR's GestureLayer with verbs wired to the shared
 * recorder, and the test injects real gestures at it through uitest.  The model gets a
 * status up front because the page has no player — the swipe math needs a duration.
 *
 * Task 3.4 added the breakpoint half of the stage: the page drives the library's tracker from
 * its own window's size events and reports every tier move through the shared recorder; the
 * test drives the page's corner marker through uitest.  (The page owns the window event's
 * single callback slot — measured 2026-10-29, a second on() for the same event on the same
 * instance replaces the first — so the page registers the one listener and does both jobs; the
 * library's own wiring, attachBreakpoint, is the components' route and rides with them in the
 * demo.)  A single click on the marker flips the window orientation (the D11 verb — the spec's
 * landscape/portrait scenario); a long-press resizes the window across a boundary (the
 * resize path — on hardware that allows window resize: this emulator's phone-form window
 * server refuses it, measured 2026-10-29, so the long-press is the real-device hook, not an
 * emulator assertion).  The test code never touches the window itself — measured 2026-10-29,
 * from the test side this app has no window (getLastWindow answers "Top window or main window
 * is not created"); the page owns the window, so the page does the window work.  The marker's
 * physical position is reported through the recorder too — it moves with the window, so the
 * test reads it fresh before every injection.  The window is restored when the test finishes.
 *
 * Task 4.1 added the list stage (the spec's 主打场景): a LazyForEach of 20 items, each item an
 * XComponent whose onLoad binds a PlayerCore and plays it (the page IS the integration here —
 * the spec says the library shall not force a play/stop policy, and the visible-area judgment
 * is the list component's own), and whose onDisAppear unbinds (the surface dies, the instance
 * lives — the survival boundary).  A spare offscreen XComponent runs ONE full lifecycle
 * (create→bind→prepare→play→stop→unbind→destroy) and reports its steady RSS delta through the
 * recorder — that is the ceiling the 100-recycle-cycle test's RSS growth must not exceed.
 * The list lives in the lower half of the page so the test's swipes have room; the gesture
 * stage keeps the upper half (the injection tests run in their own class, so the halves never
 * contend).
 */
import { window, display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { GestureModel, GestureLayer, BreakpointTracker, BreakpointTier, LayoutPanel,
  breakpointForWidth, PlayerCore, resolveUi, uiDefault, UiStyle, setRenderFlip } from '../../../../../Index';
import { recorder, SurfaceRef } from '../../shared/InjectionRecorder';

/* The page's own minimal data source (LazyForEach's contract) — 20 items, the spec's list.
 * The static set never changes, so the listener slots exist to satisfy the interface and
 * nothing more. */
class ListData {
  total: number = 20;
  private listeners: DataChangeListener[] = [];
  totalCount(): number { return this.total; }
  getData(i: number): number { return i; }
  registerDataChangeListener(l: DataChangeListener): void {
    if (this.listeners.indexOf(l) < 0)
      this.listeners.push(l);
  }
  unregisterDataChangeListener(l: DataChangeListener): void {
    const i = this.listeners.indexOf(l);
    if (i >= 0)
      this.listeners.splice(i, 1);
  }
}

@Entry
@Component
struct Index {
  private model: GestureModel = new GestureModel({
    seekTo: (t: number) => { recorder.seek.push(t); },
    setVolume: (v: number) => { recorder.volume.push(v); },
    setBrightness: (l: number) => { recorder.brightness.push(l); },
    panelTap: () => { recorder.taps++; },
    doubleTap: () => { recorder.doubleTaps++; },
    setSpeed: (r: number) => { recorder.speeds.push(r); },   /* refine-player-ux 3.2 (D-ux6) */
    panelActivity: () => { recorder.panelActivity++; },      /* refine-player-ux 3.4 (D-ux5) */
  });
  private tracker: BreakpointTracker = new BreakpointTracker();
  private win: window.Window | null = null;
  private origPx: Size = { width: 0, height: 0 };
  private landscape: boolean = false;
  private narrow: boolean = false;
  /* Task 4.1's list stage. */
  private data: ListData = new ListData();
  private players: Map<number, PlayerCore> = new Map();
  private controllers: Map<number, XComponentController> = new Map();
  private spareCtrl: XComponentController = new XComponentController();
  private listScroller: ListScroller = new ListScroller();
  private scrollCursor: number = 0;
  private testCtrlA: XComponentController = new XComponentController();
  private testCtrlB: XComponentController = new XComponentController();
  private testCtrlR: XComponentController = new XComponentController();
  private testCtrlShot: XComponentController = new XComponentController();
  private fixturePath: string = '';
  private style: UiStyle = resolveUi(uiDefault);

  aboutToAppear() {
    /* The authored quad comes out V-mirrored on both stacks this page has met (the demo's
     * measurement, docs/integration.md: the DEL-AL20 screen on 2026-12-05, the emulator on
     * 2026-12-02).  The demo asks for the flip in its aboutToAppear; the list stage is an
     * integrator too, so it asks the same way — the ask is process-global for renderers born
     * later (playback_set_render_flip), and this runs before any item's onLoad creates one.
     * Without it the stage's own screen is upside down while its fixtures are correct, which
     * is exactly how the list stage looked before this line (2026-12-05). */
    setRenderFlip(0, true);
    this.model.setStatus(0, 10000000);   /* 10 s of room to move in, position at the top */
    this.tracker.onTierChange = (t: BreakpointTier, l: LayoutPanel) => {
      hilog.info(0xC123, 'cyplayer', 'bp stage: push %{public}s', t);
      recorder.bpTiers.push(t);
    };
    const ctx = this.getUIContext().getHostContext();
    /* The module context for the fixture staging — the bare host context's filesDir is empty
     * here (the same trap the Subtitles test measured this session: an empty filesDir turns the
     * path relative and fs throws).  The tests' proven route. */
    const mctx = ctx ? ctx.getApplicationContext().createModuleContext('cyplayer_test') : undefined;
    if (ctx) {
      window.getLastWindow(ctx).then((w: window.Window) => {
        this.win = w;
        this.origPx = w.getWindowProperties().windowRect;   /* px — resize speaks px */
        w.on('windowSizeChange', (size: Size) => {
          this.tracker.setWidth(size.width / this.density());
        });
        this.tracker.setWidth(this.origPx.width / this.density());
        hilog.info(0xC123, 'cyplayer', 'bp stage: window %{public}dx%{public}d px marker %{public}d,%{public}d tier %{public}s',
          this.origPx.width, this.origPx.height, recorder.bpMarker.x, recorder.bpMarker.y, this.tracker.tier);
      }).catch((e: Error) => { hilog.error(0xC123, 'cyplayer', 'bp stage: no window: %{public}s', e.message); });
      /* Stage the fixture for the list (the tests' staging rule — rawfile -> sandbox). */
      if (mctx && mctx.filesDir) {
        /* The list stage plays the LONG fixture (45 s) — the buffer window stays full at the
         * ceiling reading; at golden.mkv's size the startup burst drains fast and the RSS
         * signal sits below the settling drift (measured 2026-10-31: lifecycle -488 KB). */
        const data = mctx.resourceManager.getRawFileContentSync('listfixture.mkv');
        const path = mctx.filesDir + '/listfixture.mkv';
        const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        fs.writeSync(file.fd, data.buffer as ArrayBuffer);
        fs.closeSync(file.fd);
        this.fixturePath = path;
      }
    }
    /* Task 4.1: the test drives the list through this channel — shell-free, so the counters
     * measure the library and not the delegator's spawns (measured 2026-10-31: 200 uitest calls
     * inflated the FD counter by +129 and the run took 12 min). */
    /* scrollToIndex is this SDK's verb (scrollListItem does not exist here — measured
     * 2026-10-31); a 6-item hop recycles about what one full-screen swipe used to. */
    recorder.scrollCmd = (dir: string) => {
      this.scrollCursor = Math.max(0, Math.min(19, this.scrollCursor + (dir === 'down' ? 6 : -6)));
      this.listScroller.scrollToIndex(this.scrollCursor);
    };
  }

  private density(): number {
    return display.getDefaultDisplaySync().densityPixels;
  }

  /* The marker's physical center: bottom-start, 120 vp box + 8 vp margin = 68 vp in from each
   * edge, in px from the window's origin. */
  private reportMarker(w: window.Window) {
    const rect = w.getWindowProperties().windowRect;
    const d = this.density();
    /* The marker sits bottom-start of the Stack — which is 55% of the window since 4.1's list
     * stage (it was the whole page through 3.4; the rotation test's click missed once the list
     * arrived — measured 2026-10-31). */
    recorder.bpMarker = { x: Math.round(rect.left + 68 * d), y: Math.round(rect.top + rect.height * 0.55 - 68 * d) };
  }

  private flip(): void {
    hilog.info(0xC123, 'cyplayer', 'bp stage: flip click, win=%{public}d', this.win ? 1 : 0);
    if (!this.win)
      return;
    this.landscape = !this.landscape;
    this.win.setPreferredOrientation(this.landscape
      ? window.Orientation.LANDSCAPE : window.Orientation.PORTRAIT)
      .then(() => { hilog.info(0xC123, 'cyplayer', 'bp stage: orientation set ok'); })
      .catch((e: Error) => { hilog.error(0xC123, 'cyplayer', 'bp stage: orientation failed: %{public}s', e.message); });
  }

  private resizeNarrow(): void {
    hilog.info(0xC123, 'cyplayer', 'bp stage: resize longpress, win=%{public}d', this.win ? 1 : 0);
    if (!this.win)
      return;
    this.narrow = !this.narrow;
    const p = this.narrow
      ? this.win.resize(Math.round(300 * this.density()), Math.round(600 * this.density()))
      : this.win.resize(this.origPx.width, this.origPx.height);
    p.then(() => { hilog.info(0xC123, 'cyplayer', 'bp stage: resize ok'); })
      .catch((e: Error) => { hilog.error(0xC123, 'cyplayer', 'bp stage: resize failed: %{public}s', e.message); });
  }

  /* ---- task 4.1: the list stage ---- */

  private rssKb(): number {
    /* /proc/self/statm field 2 = resident pages; 4 KB pages — the house's reading. */
    /* The fs route — the app reading its OWN /proc/self (the ListScene test's header states
     * why: the delegator's shell whitelist excludes cat/ls and each call adds a thread). */
    const parts = this.readProc('/proc/self/statm').split(/\s+/);
    if (parts.length < 2)
      return -1;
    return parseInt(parts[1], 10) * 4;
  }

  /* The REAL pid of the process running this code — 'ps -T' run from inside lists the caller's
   * thread tree (measured), so the PID column with the most rows is us; process.pid reports the
   * app's MAIN process, which is not this one (the ListScene test states the measurement). */
  private readProc(path: string): string {
    try {
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      const buf = new ArrayBuffer(256);
      const n = fs.readSync(file.fd, buf, { offset: 0, length: 256 });
      fs.closeSync(file.fd);
      if (n <= 0)
        return '';
      const bytes = new Uint8Array(buf, 0, n);
      let s = '';
      for (let i = 0; i < n; i++) {
        if (bytes[i] === 0)
          break;
        s += String.fromCharCode(bytes[i]);
      }
      return s.trim();
    } catch (e) {
      return '';
    }
  }

  /* Task 4.2: the test's surfaces report through here — the test is the integrator, the page
   * is just the surface provider. */
  private reportTestSurface(which: string, ctrl: XComponentController): void {
    const rect = ctrl.getXComponentSurfaceRect();
    const ref: SurfaceRef = { id: ctrl.getXComponentSurfaceId(), w: rect.surfaceWidth, h: rect.surfaceHeight };
    if (which === 'a')
      recorder.testSurfaces.a = ref;
    else if (which === 'b')
      recorder.testSurfaces.b = ref;
    else if (which === 'shot')
      recorder.testSurfaces.shot = ref;
    else
      recorder.testSurfaces.rebind = ref;
  }

  private async realPid(): Promise<number> {
    const d = abilityDelegatorRegistry.getAbilityDelegator();
    const out = (await d.executeShellCommand('ps -T')).stdResult.trim();
    const counts = new Map<number, number>();
    for (const line of out.split('\n')) {
      const cols = line.trim().split(/\s+/);
      if (cols.length >= 5 && /^\d+$/.test(cols[0])) {
        const p = parseInt(cols[0], 10);
        counts.set(p, (counts.get(p) ?? 0) + 1);
      }
    }
    let best = 0;
    let bestN = 0;
    counts.forEach((n: number, p: number) => {
      if (n > bestN) {
        bestN = n;
        best = p;
      }
    });
    return best;
  }

  private bindItem(i: number, ctrl: XComponentController): void {
    if (!this.fixturePath)
      return;
    let core = this.players.get(i);
    if (!core) {
      core = new PlayerCore();
      this.players.set(i, core);
    }
    const rect = ctrl.getXComponentSurfaceRect();
    try {
      core.bind(ctrl.getXComponentSurfaceId(), rect.surfaceWidth, rect.surfaceHeight);
    } catch (e) {
      /* The registry cap (the .d.ts: bindSurface throws with the reason) — the page skips the
       * item rather than crashing the stage.  4.4 measures the real ceiling. */
      hilog.warn(0xC123, 'cyplayer', 'list stage: item %{public}d skipped: %{public}s',
        i, (e as Error).message);
      this.players.delete(i);
      return;
    }
    core.prepare(this.fixturePath, 0);
    core.play();          /* the page is the integration — the policy is the integrator's */
  }

  /* The page's policy (the spec assigns it to the integrator): scroll-away means stop, unbind,
   * destroy — the mounted set stays bounded, which is what makes the 100-cycle test measure a
   * STEADY state.  The survival boundary (the instance living across a recycle) is 4.2's test
   * to exercise; here the cycles are full lifecycles, exactly the spec's ceiling's shape. */
  private unbindItem(i: number): void {
    const core = this.players.get(i);
    if (!core)
      return;
    core.stop();
    core.unbind();
    core.destroy();
    this.players.delete(i);
  }

  /* One full lifecycle on the spare, reported through the recorder — the ceiling the 100-cycle
   * test reads.  The spare's surface is live when onLoad fires, so the lifecycle runs there. */
  private async runSpareLifecycle(ctrl: XComponentController): Promise<void> {
    if (!this.fixturePath)
      return;
    /* One full lifecycle on the spare; the ceiling is the live-minus-destroyed delta below
     * (the process RSS drifts MBs during startup settling, measured 2026-10-29, so the two
     * readings sit one second apart around the destroy). */
    const core = new PlayerCore();
    const rect = ctrl.getXComponentSurfaceRect();
    core.bind(ctrl.getXComponentSurfaceId(), rect.surfaceWidth, rect.surfaceHeight);
    core.prepare(this.fixturePath, 0);
    core.play();
    setTimeout(() => {
      /* The steady footprint of ONE lifecycle: read RSS live (buffers filled), destroy, read RSS
       * again one second later; the delta is what one live instance holds, and the one-second
       * gap keeps the startup-settling drift out of it. */
      const a = this.rssKb();   /* live, buffers filled */
      core.stop();
      core.unbind();
      core.destroy();
      setTimeout(() => {
        const b = this.rssKb(); /* destroyed, one s later — the slow drift cancels in a - b */
        recorder.lifecycleRssKb = a - b;
        recorder.listReady = true;
        hilog.info(0xC123, 'cyplayer', 'list stage: lifecycle steady %{public}d kb, ready',
          recorder.lifecycleRssKb);
      }, 1000);
    }, 3000);
  }

  build() {
    Column() {
      Stack() {
        Column() {
          GestureLayer({ model: this.model })
        }
        .width('100%').height('100%')

        /* The breakpoint stage's control — corner-only, so the gesture tests' band is theirs. */
        Column() {
          Text('BP').fontSize(12)
        }
        .width(120).height(120)
        .margin(8)
        .backgroundColor('#33FF0000')
        .onClick(() => { this.flip(); })
        .gesture(LongPressGesture().onAction(() => { this.resizeNarrow(); }))
        /* The marker reports its own global center (vp -> px) — the window-rect math missed the
         * system-bar insets once the list stage shrank the Stack (measured 2026-10-31).  Fires
         * at mount and on every reflow, including the rotation the test drives. */
        .onAreaChange((_o: Area, n: Area) => {
          const d = this.density();
          recorder.bpMarker = {
            x: Math.round((Number(n.globalPosition.x) + Number(n.width) / 2) * d),
            y: Math.round((Number(n.globalPosition.y) + Number(n.height) / 2) * d)
          };
          hilog.info(0xC123, 'cyplayer', 'bp stage: marker reports %{public}d,%{public}d',
            recorder.bpMarker.x, recorder.bpMarker.y);   /* task 5.5 debug — the shot surface
                                                          * made this stop firing (or fire at 0) */
        })

        /* The lifecycle spare — offscreen, live surface, never touched by the injections. */
        XComponent({ id: 'bp_spare', type: XComponentType.SURFACE, controller: this.spareCtrl })
          .width(2).height(2)
          .position({ x: -10, y: -10 })
          .onLoad(() => { this.runSpareLifecycle(this.spareCtrl); })

        /* Task 4.2: the test's surfaces — tiny, offscreen, live; the test binds its own
         * PlayerCores to them (the page never touches these players). */
        XComponent({ id: 'test_a', type: XComponentType.SURFACE, controller: this.testCtrlA })
          .width(2).height(2)
          .position({ x: -10, y: -20 })
          .onLoad(() => { this.reportTestSurface('a', this.testCtrlA); })
        XComponent({ id: 'test_b', type: XComponentType.SURFACE, controller: this.testCtrlB })
          .width(2).height(2)
          .position({ x: -10, y: -30 })
          .onLoad(() => { this.reportTestSurface('b', this.testCtrlB); })
        XComponent({ id: 'test_rebind', type: XComponentType.SURFACE, controller: this.testCtrlR })
          .width(2).height(2)
          .position({ x: -10, y: -40 })
          .onLoad(() => { this.reportTestSurface('rebind', this.testCtrlR); })
        /* Task 5.5 (Screenshot.test): the frame's native size, so the GL readback answers at
         * 1:1 and byte-compares against the reference tool's extracted frame.  On-screen —
         * the screenshot test's picture is the test's own; the page just provides the glass.
         * Sized in PHYSICAL px (px2vp) — vp would density-scale the buffer (~1000x750 on the
         * DEL-AL20, task 6.2: the readback stopped being 1:1 AND the 3 MB arraybuffer alloc
         * failed; 307 KB allocs pass on this device). */
        XComponent({ id: 'test_shot', type: XComponentType.SURFACE, controller: this.testCtrlShot })
          .width(px2vp(320)).height(px2vp(240))
          .position({ x: 0, y: 0 })
          /* The house's overlay rule (3.2's landing): the shot glass sits over the BP marker's
           * click point and must not eat the injected click (measured 2026-11-02: the rotation
           * test's click landed here and the tier never moved). */
          .hitTestBehavior(HitTestMode.None)
          .onLoad(() => { this.reportTestSurface('shot', this.testCtrlShot); })
      }
      .width('100%').height('55%')

      List({ scroller: this.listScroller }) {
        LazyForEach(this.data, (i: number) => {
          ListItem() {
            XComponent({ id: 'item_' + i, type: XComponentType.SURFACE,
                         controller: this.ctrlFor(i) })
              /* 330 vp ~ one visible item (the list's viewport): the emulator's measured ceiling
               * is ~1-2 GL contexts (2026-10-31: eglSwapBuffers floods + LMK killed the app at
               * 4-5 players); peak 2 at the handoff, so the 100-cycle recycle path runs fully.
               * 4.4 records the ceiling for the integration doc; the 8-slot registry stays the
               * declared cap for real devices. */
              .width('100%').height(330)
              .onLoad(() => { this.bindItem(i, this.ctrlFor(i)); })
              .onDisAppear(() => { this.unbindItem(i); })
          }
        }, (i: number) => 'item_' + i)
      }
      .width('100%').height('45%')
      .cachedCount(1)   /* the viewport holds one item: one kept ahead is the whole live set */
    }
    .width('100%').height('100%')
  }

  private ctrlFor(i: number): XComponentController {
    let c = this.controllers.get(i);
    if (!c) {
      c = new XComponentController();
      this.controllers.set(i, c);
    }
    return c;
  }
}
