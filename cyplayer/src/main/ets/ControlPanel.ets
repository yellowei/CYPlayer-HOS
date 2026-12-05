/*
 * Task 3.1's control panel — the ui-layer spec's 控制面板 requirement, the first component of
 * the ArkUI layer (D1: the UI layer lives in the HAR; the demo consumes it).
 *
 * WHAT THE SPEC ASKS FOR, and what this file therefore is: 播放/暂停, a progress bar WITH the
 * buffered segment (the three numbers come from playbackStatus — playback.h states what each
 * one honestly is), 全屏切换 (D11: the window-orientation API, managed in-library — the source
 * project's AppDelegate contract, HarmonyOS-style), 返回, 标题, 更多设置入口, 截图入口; the
 * panel auto-hides after an inactivity timeout and shows a REPLAY entry when fullscreen
 * playback has ended (the Completed state — PlayerCore's event edge).
 *
 * THE SPLIT IS THE POINT: PanelModel is the show/hide/timer logic, pure and testable (the
 * spec's scenario — show, 3 s no-op, hidden, click, shown — runs against it in ohosTest
 * without rendering); the @Component below is thin rendering over it.  D9 put the state machine
 * in ArkTS because pure logic is the cheap thing to test; the same reasoning puts this logic
 * here, one floor down from the pixels.
 *
 * THE TAP: the spec's 手势 requirement (3.2) owns the full gesture layer; the panel's scenario
 * (自动隐藏与唤出) names the single click that re-shows, so the container's onClick lands here
 * and the rest of the gesture layer joins it in 3.2.
 *
 * The timeout is the spec scenario's number: 3 seconds.  It is a parameter with that default
 * because the source project's panel had the same shape and the settings-api may want it
 * host-tunable later; nothing tunes it today.
 */
import native from 'libcyplayer_native.so';
import { window } from '@kit.ArkUI';          /* the window API lives in the ArkUI kit here */
import { BreakpointTracker, BreakpointTier, LayoutPanel, layoutFor } from './Breakpoint';
import { attachBreakpoint } from './BreakpointObserver';
import { UiStyle, resolveUi, uiDefault } from './UiSettings';
import { GestureModel } from './GestureLayer';

/* The .d.ts's PlaybackStatus, mirrored by hand — PlayerCore.ets's convention for crossing the
 * bridge from inside the HAR (importing the HAR's own Index would cycle: Index re-exports this
 * component).  The numbers' meanings are playback.h's. */
interface PanelStatus {
  position_us: number;
  buffered_us: number;
  duration_us: number;
}

/* The pure logic: visibility + the inactivity timer.  No ArkUI, no native — the test drives
 * this directly.  onVisibleChange lets the component mirror it into @State. */
export class PanelModel {
  visible: boolean = false;
  private timeoutMs: number;
  private timer: number = -1;
  onVisibleChange: ((visible: boolean) => void) | null = null;

  constructor(timeoutMs: number = 3000) {
    this.timeoutMs = timeoutMs;
  }

  show(): void {
    this.setVisible(true);
    this.arm();
  }

  hide(): void {
    this.setVisible(false);
  }

  /* Any interaction re-arms the timer (the spec: 无操作超时后自动隐藏 — activity is the thing
   * the timeout measures). */
  activity(): void {
    if (this.visible)
      this.arm();
  }

  /* The scenario's click: toggle.  Hidden -> show (and arm); visible -> the timer re-arms,
   * and a click while visible HIDES (the source's panel toggled; the spec's 单击切换显隐 says
   * the same from the gesture side). */
  tap(): void {
    if (this.visible) {
      this.cancel();
      this.setVisible(false);
    } else {
      this.show();
    }
  }

  dispose(): void {
    this.cancel();
  }

  private arm(): void {
    this.cancel();
    this.timer = setTimeout(() => {
      this.timer = -1;
      this.setVisible(false);
    }, this.timeoutMs);
  }

  private cancel(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  private setVisible(v: boolean): void {
    if (this.visible === v)
      return;
    this.visible = v;
    if (this.onVisibleChange)
      this.onVisibleChange(v);
  }
}

/* The verbs the panel exposes — the spec's list, each one a callback the host wires (the demo
 * wires them to PlayerCore; back/title live there too).  onFullscreen is optional: the panel
 * performs D11's window-orientation flip ITSELF when the host gives no callback — the source
 * project's AppDelegate contract, HarmonyOS-style, managed in-library. */
export interface ControlPanelCallbacks {
  onPlayPause: () => void;
  onBack: () => void;
  onMore: () => void;
  onScreenshot: () => void;
  onReplay: () => void;
  onFullscreen?: () => void;
}

/* The component.  `model` carries the show/hide logic (the test drives the model, this mirrors
 * it); `state` is PlayerCore's current PlayerState as a number (the panel shows the replay
 * entry at Completed — the spec's 全屏播放结束时显示重播入口); `title` is the host's.  The
 * progress bar polls playbackStatus() while visible — the bridge's own numbers, no invented
 * smoothing.  Icons are Unicode glyphs on purpose: no dependency on resource names this SDK
 * may or may not ship. */
@Component
export struct ControlPanel {
  model: PanelModel = new PanelModel();
  title: string = '';
  state: number = 0;                       /* PlayerState — Completed (4) shows the replay entry */
  callbacks: ControlPanelCallbacks | null = null;
  @State visible: boolean = false;
  @State status: PanelStatus = { position_us: -1, buffered_us: -1, duration_us: -1 };
  private poll: number = -1;
  /* Task 3.4's breakpoint state (D11): the tracker is the model's (Breakpoint.ets — pure), this
   * is the mirror the pixels read.  A host that wants one listener for the whole player passes
   * the same tracker to every panel; the default is this panel's own. */
  tracker: BreakpointTracker = new BreakpointTracker();
  private detach: (() => void) | null = null;
  @State layout: LayoutPanel = layoutFor('sm');
  /* Task 3.5: the resolved style (icons/colors/thickness — UiSettings's contract; the defaults
   * ARE the shipped look, so an unwired host draws exactly what it drew before).  The lock
   * button is the 锁屏 requirement's UI: the STATE is GestureModel's (3.2 landed it), the panel
   * mirrors it and owns the button; fullscreen is the host's flag (the spec scopes 锁定 to
   * fullscreen playback).  When locked, every panel input is dead except unlock — and the panel
   * does not auto-hide (an unlock button that timed away would strand the lock). */
  style: UiStyle = resolveUi(uiDefault);
  gestureModel: GestureModel | null = null;
  isFullscreen: boolean = false;   /* not 'fullscreen' — the component has a fullscreen() method
                                    * and the names would collide */
  /* Task 6.3b interstitial (4.1): WHERE the three numbers come from.  Unset = native's default
   * instance, the panel's only source before PlayerView existed; a host playing a registry
   * instance (a list item) passes its own reader, because playbackStatus() only ever answers
   * the default. */
  statusOf: (() => PanelStatus) | null = null;
  @State locked: boolean = false;

  aboutToAppear(): void {
    this.visible = this.model.visible;
    this.model.onVisibleChange = (v: boolean) => { this.visible = v; };
    this.layout = this.tracker.layout;
    this.tracker.onTierChange = (t: BreakpointTier, l: LayoutPanel) => { this.layout = l; };
    const ctx = this.getUIContext().getHostContext();
    if (ctx) {
      attachBreakpoint(ctx, this.tracker).then((d: () => void) => { this.detach = d; });
    }
    this.poll = setInterval(() => {
      if (this.visible) {
        /* Field-for-field, not an assignment: ArkTS bans structural typing
         * (arkts-no-structural-typing), so the bridge's shape and this file's mirror of it do
         * not assign to each other — the fields are copied, which is also the honest read. */
        const s = this.statusOf ? this.statusOf() : native.playbackStatus();
        this.status = { position_us: s.position_us, buffered_us: s.buffered_us,
          duration_us: s.duration_us };
      }
    }, 500);
  }

  aboutToDisappear(): void {
    if (this.poll >= 0)
      clearInterval(this.poll);
    this.model.onVisibleChange = null;
    this.tracker.onTierChange = null;
    if (this.detach) {
      this.detach();
      this.detach = null;
    }
  }

  private frac(v: number): string {
    if (this.status.duration_us <= 0 || v < 0)
      return '0%';
    const f = v / this.status.duration_us;
    return (f > 1 ? 1 : f) * 100 + '%';
  }

  private fullscreen(): void {
    if (this.callbacks && this.callbacks.onFullscreen) {
      this.callbacks.onFullscreen();
      return;
    }
    /* D11: the window-orientation API, in-library — the panel's own verb, no host callback
     * required.  Best-effort: a window server that refuses is the window server's answer. */
    /* getUIContext().getHostContext() — the demo's own route to the context; bare getContext
     * lands on any, which arkts-no-any-unknown refuses. */
    const ctx = this.getUIContext().getHostContext();
    if (!ctx)
      return;
    window.getLastWindow(ctx).then((w: window.Window) => {
      /* D11's orientation API: landscape IS fullscreen here; back is portrait.  The member
       * names are this SDK's (measured — the *_ROTATION_* spellings are not in it). */
      const props = w.getWindowProperties();
      const next = props.windowRect.width > props.windowRect.height
        ? window.Orientation.PORTRAIT : window.Orientation.LANDSCAPE;
      w.setPreferredOrientation(next).catch(() => {});
    }).catch(() => {});
  }

  build() {
    Stack() {
      /* The tap target — the spec's 单击 toggle, the scenario's re-show.  Full-bleed and
       * behind everything; the buttons above it consume their own taps. */
      Column()
        .width('100%').height('100%')
        .onClick(() => { if (this.locked) return; this.model.activity(); this.model.tap(); })

      if (this.visible) {
        Column() {
          Row() {
            Button({ type: ButtonType.Circle }) { Text(this.style.iconBack).fontSize(22) }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onBack(); })
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
              .margin({ right: this.layout.gapVp })
            Text(this.title).fontSize(16).fontColor(Color.White).layoutWeight(1)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ right: this.layout.gapVp })
            Button({ type: ButtonType.Circle }) { Text(this.style.iconMore).fontSize(18) }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onMore(); })
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
              .margin({ right: this.layout.gapVp })
            Button({ type: ButtonType.Circle }) { Text('◉').fontSize(16) }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onScreenshot(); })
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
            /* The lock button — the 锁屏 requirement's entry, fullscreen only (the spec scopes
             * 锁定 to 全屏播放).  It is the one control that lives while locked (it becomes the
             * unlock button; the settings-api names both icons). */
            if (this.isFullscreen) {
              Button({ type: ButtonType.Circle }) {
                Text(this.locked ? this.style.iconUnlock : this.style.iconLock).fontSize(16)
              }
              .onClick(() => {
                if (!this.gestureModel)
                  return;
                this.locked = !this.locked;
                if (this.locked)
                  this.gestureModel.lock();
                else
                  this.gestureModel.unlock();
              })
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
            }
          }
          .width('100%').padding({ left: this.layout.hPaddingVp, right: this.layout.hPaddingVp,
            top: 8, bottom: 8 })

          Blank()

          if (this.state === 4) {   /* Completed — the spec's replay entry */
            Button({ type: ButtonType.Circle }) {
              Text(this.style.replayText !== '' ? this.style.replayText : this.style.iconReplay)
                .fontSize(this.style.replayFontSize)
            }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onReplay(); })
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
          }

          Row() {
            Button({ type: ButtonType.Circle }) { Text(this.state === 2 ? this.style.iconPause : this.style.iconPlay).fontSize(18) }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onPlayPause(); })
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
              .margin({ right: this.layout.gapVp })
            /* The progress bar WITH the buffered segment — track, buffered, progress, in
             * order; the numbers are the bridge's (playbackStatus), polled while visible. */
            Stack({ alignContent: Alignment.TopStart }) {
              Row().width('100%').height(this.style.progressThickness)
                .backgroundColor(this.style.progressTrackColor).borderRadius(2)
              Row().width(this.frac(this.status.buffered_us)).height(this.style.progressThickness)
                .backgroundColor(this.style.progressBufferedColor).borderRadius(2)
              Row().width(this.frac(this.status.position_us)).height(this.style.progressThickness)
                .backgroundColor(this.style.progressPlayedColor).borderRadius(2)
            }
            .layoutWeight(1).height(20)
            .margin({ right: this.layout.gapVp })
            Button({ type: ButtonType.Circle }) { Text(this.style.iconFullscreen).fontSize(16) }
              .onClick(() => { if (this.locked) return; this.model.activity(); this.fullscreen(); })
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
          }
          .width('100%').padding({ left: this.layout.hPaddingVp, right: this.layout.hPaddingVp,
            top: 8, bottom: 8 })
        }
        .width('100%').height('100%')
        .constraintSize({ maxWidth: this.layout.maxContentWidthVp > 0
          ? this.layout.maxContentWidthVp : '100%' })
        .backgroundColor('#99000000')   /* the scrim — solid on purpose: ArkTS tuple literals
                                         * inside linearGradient's colors array are a typing
                                         * argument this file does not need to have */
      }
    }
    .width('100%').height('100%')
  }
}
