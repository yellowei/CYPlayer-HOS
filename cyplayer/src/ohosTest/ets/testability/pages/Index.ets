/*
 * The test module's page — the Hello World scaffold, repurposed as the gesture-injection
 * test's stage (task 3.2): it hosts the HAR's GestureLayer with verbs wired to the shared
 * recorder, and the test injects real gestures at it through uitest.  The model gets a
 * status up front because the page has no player — the swipe math needs a duration.
 *
 * Task 3.4 added the breakpoint half of the stage: the page attaches the library's own wiring
 * (attachBreakpoint — the same code the panels use) to its own window, and every tier move
 * lands in the recorder's bpTiers.  The corner marker is the control: a single click flips the
 * window orientation (the D11 verb — the spec's 横竖屏切换 scenario), a long-press resizes the
 * window across a boundary (the 窗口尺寸变化 path — on hardware that allows window resize: this
 * emulator's phone-form window server refuses it, measured 2026-10-29, so the long-press is the
 * real-device hook, not an emulator assertion).
 * The marker is corner-only so the gesture tests' center-band coordinates stay theirs, and the
 * test code never touches the window itself — from the test side this app has no window
 * (measured: getLastWindow answers "Top window or main window is not created"); the page owns
 * the window, so the page does the window work and reports through the recorder.
 */
import { window, display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { GestureModel, GestureLayer, BreakpointTracker, BreakpointTier, LayoutPanel,
  breakpointForWidth } from '../../../../../Index';
import { recorder } from '../../shared/InjectionRecorder';

@Entry
@Component
struct Index {
  private model: GestureModel = new GestureModel({
    seekTo: (t: number) => { recorder.seek.push(t); },
    setVolume: (v: number) => { recorder.volume.push(v); },
    setBrightness: (l: number) => { recorder.brightness.push(l); },
    panelTap: () => { recorder.taps++; },
    doubleTap: () => { recorder.doubleTaps++; },
  });
  private tracker: BreakpointTracker = new BreakpointTracker();
  private win: window.Window | null = null;
  private origPx: Size = { width: 0, height: 0 };
  private landscape: boolean = false;
  private narrow: boolean = false;

  aboutToAppear() {
    this.model.setStatus(0, 10000000);   /* 10 s of room to move in, position at the top */
    this.tracker.onTierChange = (t: BreakpointTier, l: LayoutPanel) => {
      hilog.info(0xC123, 'cyplayer', 'bp stage: push %{public}s', t);
      recorder.bpTiers.push(t);
    };
    const ctx = this.getUIContext().getHostContext();
    if (ctx) {
      window.getLastWindow(ctx).then((w: window.Window) => {
        this.win = w;
        this.origPx = w.getWindowProperties().windowRect;   /* px — resize speaks px */
        /* ONE listener for the window event — measured 2026-10-29: a second on() for the same
         * event on the same instance replaces the first, so the page (which owns this window)
         * registers the single callback and does both jobs: drive the library's tracker (the
         * model under test) and report where the marker physically is (it moves with the window
         * — rotation swaps it, resize shrinks it — and the test reads it fresh every time).
         * The library's own wiring, attachBreakpoint, is the COMPONENTS' route — the panels use
         * it; the page would need a second slot to use it too, and that slot is taken. */
        w.on('windowSizeChange', (size: Size) => {
          this.tracker.setWidth(size.width / this.density());
          this.reportMarker(w);
        });
        this.tracker.setWidth(this.origPx.width / this.density());
        this.reportMarker(w);
        hilog.info(0xC123, 'cyplayer', 'bp stage: window %{public}dx%{public}d px marker %{public}d,%{public}d tier %{public}s',
          this.origPx.width, this.origPx.height, recorder.bpMarker.x, recorder.bpMarker.y, this.tracker.tier);
      }).catch((e: Error) => { hilog.error(0xC123, 'cyplayer', 'bp stage: no window: %{public}s', e.message); });
    }
  }

  private density(): number {
    return display.getDefaultDisplaySync().densityPixels;
  }

  /* The marker's physical center: bottom-start, 120 vp box + 8 vp margin = 68 vp in from each
   * edge, in px from the window's origin. */
  private reportMarker(w: window.Window) {
    const rect = w.getWindowProperties().windowRect;
    const d = this.density();
    recorder.bpMarker = { x: Math.round(rect.left + 68 * d), y: Math.round(rect.top + rect.height - 68 * d) };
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

  build() {
    Stack({ alignContent: Alignment.BottomStart }) {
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
    }
    .width('100%').height('100%')
  }
}
