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
import native from 'libcyffmpeg.so';
import { window } from '@kit.ArkUI';          /* the window API lives in the ArkUI kit here */
import { BreakpointTracker, BreakpointTier, LayoutPanel, layoutFor } from './Breakpoint';
import { attachBreakpoint } from './BreakpointObserver';
import { UiStyle, resolveUi, uiDefault } from './UiSettings';
import { StyleIcon } from './StyleIcon';   /* player-ui-polish 2.1 (D2): the shared icon renderer —
                                           * '' = built-in vector, non-empty = the host's glyph */
import { GestureModel } from './GestureLayer';
import { formatTimeUs } from './TimeFormat';   /* refine-player-ux 2.1's formatter — the panel's
                                                * both-ends time text and the drag bubble (2.3) */

/* 5.1 (D-ux1): the scrim's gradient stops, typed at file scope.  The old solid backgroundColor
 * existed to dodge a typing argument — a bare tuple literal in linearGradient's colors array —
 * so the array gets a type and a name here instead.  Top and bottom bands dark (the controls
 * sit there and stay readable), the middle transparent (the picture shows through): the
 * gradient frames the controls instead of flattening them. */
const SCRIM_STOPS: Array<[ResourceColor, number]> = [
  ['#B3000000', 0.0],
  ['#26000000', 0.5],
  ['#B3000000', 1.0],
];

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
  /* D-ux4 (refine-player-ux 4.1): the playback-state input.  `playing` defaults true — a host
   * that never calls setPlaying() behaves exactly as before 4.1.  The stickiness is gated by
   * the settings key panelStayOnPause (暂停期间面板不自动隐藏开关, default on): off restores
   * the pre-4.1 behavior — the panel auto-hides even while paused. */
  private playing: boolean = true;
  private locked: boolean = false;   /* 4.2 (D-ux4's other risk): the lock's panel-suppression
                                      * flag — see setLocked */
  private stayOnPause: boolean;
  onVisibleChange: ((visible: boolean) => void) | null = null;

  constructor(timeoutMs: number = 3000, stayOnPause?: boolean) {
    this.timeoutMs = timeoutMs;
    this.stayOnPause = stayOnPause === undefined ? resolveUi(uiDefault).panelStayOnPause
      : stayOnPause;
  }

  /* The playback-state input: while paused (sticky on), arm() does not schedule the hide.
   * Pausing CANCELS a pending hide — the panel was shown and armed while playing; the pause
   * kills the countdown so the panel stays.  Resume does not arm: the next activity() re-arms
   * (the spec's 恢复播放后超时规则重新生效), so resuming does not start a 3 s countdown under
   * a user who is just watching. */
  setPlaying(playing: boolean): void {
    if (this.playing === playing)
      return;
    this.playing = playing;
    /* Sticky: a hide scheduled during playing dies with the pause.  Gated on stayOnPause —
     * with the switch off, pausing must not touch the timer (the pre-4.1 behavior: the panel
     * auto-hides even while paused).  Device-measured 2026-12-20: an ungated cancel made the
     * sticky-off test pass pause-sticky through the back door. */
    if (!playing && this.stayOnPause)
      this.cancel();
  }

  /* The lock's panel-suppression input.  4.2: while locked, arm() is gated (nothing times away
   * to strand the lock) and a pending hide is cancelled.  player-ui-design 2.4 (D-design5):
   * locking now HIDES the overlay outright — the unlock pill (gated on the lock, not on
   * `visible`) is the one live control — and unlocking RESTORES it (show + arm, the normal
   * timeout rule resumes). */
  setLocked(locked: boolean): void {
    if (this.locked === locked)
      return;
    this.locked = locked;
    if (locked) {
      this.cancel();
      /* 2.4: the overlay hides; the tap target's locked guard keeps taps from revealing it */
      this.setVisible(false);
    } else {
      this.show();   /* 2.4: unlocking restores — the overlay returns and re-arms */
    }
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
    /* D-ux4: paused + sticky -> the panel stays, no hide is scheduled.  (Resume does not arm
     * here — the next activity() re-arms; see setPlaying's doc.) */
    if (!this.playing && this.stayOnPause)
      return;
    /* 4.2: locked -> the same shape as paused+sticky — arm() schedules nothing, so the panel
     * (and the unlock button inside it) cannot time away and strand the lock. */
    if (this.locked)
      return;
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
  onCast?: () => void;            /* player-ui-design 2.3 (D-design4): the cast entry's hook —
                                   * the mechanism is the host's; the HAR adds the button only */
  onNext?: () => void;            /* player-ui-polish 2.3 (D3): the next-episode entry — rendered
                                   * ONLY when the host provides this callback (the spec's
                                   * 下一集入口按回调显隐); the mechanism (联播) is the host's */
  /* hwdecode-builtin: the built-in decode chip's hooks.  onToggleHwDecode fires when the chip is
   * usable (hwStatus 0) and tapped — the owner (PlayerView) writes the preference and re-opens to
   * apply it.  onHwUnavailable fires when the chip is greyed out and tapped, carrying the reason
   * (1 = 未引入硬解SDK, 2 = 当前设备不支持硬解) for the owner to surface.  Both optional: a bare
   * ControlPanel still renders the chip's availability state, the action is the owner's to wire. */
  onToggleHwDecode?: () => void;
  onHwUnavailable?: (reason: number) => void;
}

/* player-ui-design 2.2 (D-design3): a host-supplied quick entry — a bottom-row chip that fires
 * its action on click.  Mirrors MenuEntry's host-supplied shape (the host builds the array, the
 * view renders it); the design's [1.0x][字幕][选集] are the demo's first.  label is the chip's
 * text; action is what the click does — the host decides (it may open a menu tab, toggle a
 * setting, or seek).  Plain field on the panel, host-set-once like menuEntries. */
export interface QuickEntry {
  label: string;
  action: () => void;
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
  /* player-ui-polish 2.2 (D3): the optional second title line (the design's 第 3 集 · 1080P ·
   * 已缓存 82%) — host-supplied; '' keeps the single-line look. */
  subtitle: string = '';
  /* @Prop (2026-12-22): PlayerView pushes its @State state here — a plain field only takes the
   * value at construction, so the play/pause icon, the center play button and the replay entry
   * never followed the real playback state (measured: the bottom-left button stayed ▶ while
   * playing and paused stayed icon-less).  The one-way sync re-renders the panel on every
   * Playing(2)/Paused(3)/Completed(4) transition. */
  @Prop state: number = 0;                 /* PlayerState — Completed (4) shows the replay entry */
  callbacks: ControlPanelCallbacks | null = null;
  /* player-ui-design 2.2 (D-design3): the host's quick entries — bottom-row chips that fire
   * their action on click.  Plain field (host-set-once, like menuEntries); null = no chips. */
  quickEntries: QuickEntry[] | null = null;
  /* hwdecode-builtin: the built-in decode chip.  hwStatus is probed in aboutToAppear from
   * native.hwDecodeStatus(): 0 = usable, 1 = hwdecode module not bundled, 2 = device has no
   * hardware decode.  The chip is usable only at 0; otherwise greyed out, and tapping it shows
   * the matching hint (1 → 未引入硬解SDK, 2 → 当前设备不支持硬解).  Follows the dependency AND the
   * device, never the kernel, and needs no host wiring.  hwDecodeOn is the current preference
   * (PlayerView pushes it via @Prop so the chip's 开/关 label follows the toggle). */
  @State hwStatus: number = 1;
  @Prop hwDecodeOn: boolean = true;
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
   * mirrors it and owns the button; fullscreen is the panel's own flag as of 4.2 (the spec scopes 锁定 to
   * fullscreen playback).  When locked, every panel input is dead except unlock — and the panel
   * does not auto-hide (an unlock button that timed away would strand the lock). */
  style: UiStyle = resolveUi(uiDefault);
  gestureModel: GestureModel | null = null;
  @State isFullscreen: boolean = false;   /* not 'fullscreen'— the component has a fullscreen() method
                                    * — the component has a fullscreen() method and the names
                                    * would collide.  4.2 made it real: the panel OWNS this flag —
                                    * fullscreen()'s window path writes the orientation it requests
                                    * (landscape IS fullscreen, D11), so the lock button renders
                                    * and the lock's suppression engages with no host wiring
                                    * (PlayerView stopped hardcoding isFullscreen: false). */
  /* Task 6.3b interstitial (4.1): WHERE the three numbers come from.  Unset = native's default
   * instance, the panel's only source before PlayerView existed; a host playing a registry
   * instance (a list item) passes its own reader, because playbackStatus() only ever answers
   * the default. */
  statusOf: (() => PanelStatus) | null = null;
  @State locked: boolean = false;
  /* refine-player-ux 2.3 (D-ux3): the progress bar IS a drag target — D-ux3's layout target:
   * | 01:23:45  =====O=====buffered====  02:05:10  [⛶] |.  The @State pair mirrors the model's
   * preview while dragging so EVERY progress read (knob, played bar, left-end time text)
   * renders the PREVIEW position — not the 500 ms-polled one. */
  @State dragging: boolean = false;
  @State previewUs: number = -1;
  private barWidth: number = 0;            /* vp, from the bar Stack's onAreaChange.  NOT @State:
                                            * it is stable during a drag (the re-renders come from
                                            * previewUs), and a state write per layout tick would
                                            * re-render for nothing */
  private barGlobalX: number = 0;          /* vp, the bar's window-global left edge (same
                                            * onAreaChange).  PanGesture's offsetX is the displacement
                                            * from the gesture START, not a position — the absolute
                                            * finger x is fingerList[0].globalX minus this edge
                                            * (2026-12-27: passing offsetX straight into dragTo made
                                            * every drag preview from ~0, so any press-and-move seeked
                                            * to the beginning regardless of where the finger landed). */
  private fallbackModel: GestureModel = new GestureModel();
                                            /* drag sink for hosts that wire no gestureModel: the
                                            * preview/knob still work, the commit lands on the
                                            * model's no-op verbs.  PlayerView wires the real one. */

  aboutToAppear(): void {
    /* hwdecode-builtin: probe once whether the optional hwdecode module is bundled — drives the
     * built-in decode chip's usable / greyed-out state with zero host wiring. */
    this.hwStatus = native.hwDecodeStatus();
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
        /* 2.3: the poll feeds the drag model too — previewSeek clamps against durationUs and
         * the anchor keeps the preview stable across polls, but the model must KNOW the fresh
         * duration (D-ux3's two entry points share one model; the host's verbs get the commit) */
        (this.gestureModel ?? this.fallbackModel).setStatus(s.position_us, s.duration_us);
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

  /* D-ux3's render read (task 2.3): while dragging, every progress read shows the preview
   * position — not the 500 ms-polled one. */
  private playedPos(): number {
    return this.dragging ? this.previewUs : this.status.position_us;
  }

  private playedFrac(): number {
    const d = this.status.duration_us;
    const p = this.playedPos();
    if (d <= 0 || !(p > 0))
      return 0;
    return p > d ? 1 : p / d;
  }

  private knobX(): number {
    return this.barWidth * this.playedFrac() - 7;   /* 7 = half the 14 vp knob */
  }

  /* The drag's three edges — the simulated drag ControlPanel.test drives, live.  dragTo maps
   * finger x (ArkUI gesture coords are vp, the same unit as barWidth) to an ABSOLUTE target
   * and previews it: every move previews, ZERO kernel seeks per move (D-ux3 — kernel B's seek
   * is flush+reseek, a 1 s drag at 60 fps would be ~60 of them).  dragEnd commits the ONE
   * seekTo; dragCancel commits nothing.  The host's gestureModel is the real commit path
   * (PlayerView wires it); the fallback keeps an unwired host draggable. */
  private dragTo(xPx: number): void {
    if (this.locked || !this.style.progressGesture)
      return;
    if (this.barWidth <= 0 || this.status.duration_us <= 0)
      return;
    const gm = this.gestureModel ?? this.fallbackModel;
    gm.previewSeek(xPx / this.barWidth * this.status.duration_us);
    this.previewUs = gm.previewPositionUs();
    this.dragging = true;
  }

  private dragEnd(): void {
    const target = this.previewUs;
    this.dragging = false;
    this.previewUs = -1;
    (this.gestureModel ?? this.fallbackModel).release();   /* 松手即生效 — the ONE seekTo */
    if (target >= 0)
      /* Optimistic: the bar sits at the committed target now — the 500 ms poll corrects it to
       * the true position once the seek lands, so it does not snap back to a stale poll. */
      this.status = { position_us: target, buffered_us: this.status.buffered_us,
        duration_us: this.status.duration_us };
  }

  private dragCancel(): void {
    this.dragging = false;
    this.previewUs = -1;
    (this.gestureModel ?? this.fallbackModel).cancel();
  }

  private fullscreen(): void {
    /* Surface-resize note (2026-12-22): when the host supplies onFullscreen, the HOST owns the
     * transition (it flips the orientation and expands the view); the panel reads the current
     * orientation, mirrors the resulting fullscreen intent into isFullscreen (the lock rail's
     * gate, the one place this used to be written), then hands the click over.  No host
     * callback: the in-library orientation fallback remains (D11). */
    const ctx = this.getUIContext().getHostContext();
    if (!ctx) {
      if (this.callbacks && this.callbacks.onFullscreen)
        this.callbacks.onFullscreen();
      return;
    }
    window.getLastWindow(ctx).then((w: window.Window) => {
      /* D11's orientation API: landscape IS fullscreen here; back is portrait.  The member
       * names are this SDK's (measured — the *_ROTATION_* spellings are not in it). */
      const props = w.getWindowProperties();
      const next = props.windowRect.width > props.windowRect.height
        ? window.Orientation.PORTRAIT : window.Orientation.LANDSCAPE;
      /* 4.2: the RESULT flows into the panel's own state, written HERE — not via an orientation
       * listener, because the window-event callback slot is single per instance and a second
       * one would replace BreakpointTracker's (measured, old change 3.4). */
      this.isFullscreen = next === window.Orientation.LANDSCAPE;
      if (this.callbacks && this.callbacks.onFullscreen) {
        this.callbacks.onFullscreen();
        return;
      }
      w.setPreferredOrientation(next).catch(() => {});
    }).catch(() => {
      /* window server unreachable: still tell the host the click happened */
      if (this.callbacks && this.callbacks.onFullscreen)
        this.callbacks.onFullscreen();
    });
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
            Button({ type: ButtonType.Circle }) {
              StyleIcon({ glyph: this.style.iconBack, iconKey: 'iconBack', iconSize: 19 })
            }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onBack(); })
              .backgroundColor('#52000000')   /* 2.1 (D3): the design's rgba(0,0,0,.32) button base */
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
              .margin({ right: this.layout.gapVp })
            /* 2.2 (D3): the two-line title — the main line plus the host's optional subtitle. */
            Column() {
              Text(this.title).fontSize(15).fontWeight(FontWeight.Bold).fontColor(Color.White)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              if (this.subtitle !== '') {
                Text(this.subtitle).fontSize(11).fontColor('#B8FFFFFF')
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%').margin({ top: 2 })
              }
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
            .margin({ right: this.layout.gapVp })
            /* player-ui-design 2.3 (D-design4): the cast entry — a button + the host's onCast
             * callback.  player-ui-polish 2.1: its icon rides the iconCast settings key. */
            Button({ type: ButtonType.Circle }) {
              StyleIcon({ glyph: this.style.iconCast, iconKey: 'iconCast', iconSize: 17 })
            }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks && this.callbacks.onCast) this.callbacks.onCast(); })
              .backgroundColor('#52000000')
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
              .margin({ right: this.layout.gapVp })
            Button({ type: ButtonType.Circle }) {
              StyleIcon({ glyph: this.style.iconMore, iconKey: 'iconMore', iconSize: 18 })
            }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onMore(); })
              .backgroundColor('#52000000')
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
              .margin({ right: this.layout.gapVp })
            Button({ type: ButtonType.Circle }) {
              StyleIcon({ glyph: this.style.iconScreenshot, iconKey: 'iconScreenshot', iconSize: 17 })
            }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onScreenshot(); })
              .backgroundColor('#52000000')
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
          }
          .width('100%').padding({ left: this.layout.hPaddingVp, right: this.layout.hPaddingVp,
            top: 8, bottom: 8 })

          Blank()

          if (this.state === 4) {   /* Completed — the spec's replay entry */
            Button({ type: ButtonType.Circle }) {
              if (this.style.replayText !== '') {
                Text(this.style.replayText).fontSize(this.style.replayFontSize)
              } else {
                StyleIcon({ glyph: this.style.iconReplay, iconKey: 'iconReplay', iconSize: 26 })
              }
            }
              .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onReplay(); })
              .backgroundColor('#52000000')
              .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
          }

          /* player-ui-polish 2.3 (D3): the bottom is TWO rows — the progress row (time + bar +
           * time) and the button row (left group: play/pause + next; right group: the host's
           * quick chips + fullscreen).  The drag/preview/buffer logic is unchanged; only the
           * arrangement moved (the design's .progress-row / .btn-row split). */
          Row() {
            Text(formatTimeUs(this.playedPos()))
              .fontSize(11).fontColor(this.style.feedbackColor)
              .margin({ right: this.layout.gapVp })
            /* Alignment.Start（左 + 垂直居中）不是 Center：Stack 会把每个子 Row 按宽度居中，
             * buffered/played 两条百分比宽度的 Row 就各自从中间向两端长（用户实测 2026-12-24：
             * 进度条不是从左到右加载）。knob 与气泡走 position() 绝对定位，不受对齐影响。 */
            Stack({ alignContent: Alignment.Start }) {
              Row().width('100%').height(this.style.progressThickness)
                .backgroundColor(this.style.progressTrackColor)
                .borderRadius(this.style.progressThickness / 2)   /* rounded, per 2.3 */
              Row().width(this.frac(this.status.buffered_us)).height(this.style.progressThickness)
                .backgroundColor(this.style.progressBufferedColor)
                .borderRadius(this.style.progressThickness / 2)
              Row().width(this.frac(this.playedPos())).height(this.style.progressThickness)
                .backgroundColor(this.style.accentColor)   /* 5.1 (D-design1): the played bar
                                                             * carries the theme accent (green) */
                .borderRadius(this.style.progressThickness / 2)
              /* 2.4 (D3): the knob is a WHITE dot with an accent halo (the design's white
               * thumb + rgba(accent,.28) ring — activeBg IS that 18% accent), scaling 1.35
               * while dragging.  The halo circle is 22 vp, the dot 14 vp; knobX() returns the
               * dot's left edge (center − 7), so the halo sits 4 vp further left. */
              Stack() {
                Circle().width(22).height(22).fill(this.style.activeBg)
                Circle().width(14).height(14).fill(Color.White)
              }
              .width(22).height(22)
              .position({ x: this.knobX() - 4, y: 1 })   /* 1 = (24 − 22) / 2 */
              .scale({ x: this.dragging ? 1.35 : 1, y: this.dragging ? 1.35 : 1 })
              /* The preview bubble — human time, ONLY while dragging (D-ux3).  -40 centers the
               * ~80 vp bubble on the knob; HitTestMode.None is the standing overlay lesson —
               * an overlay that eats the click breaks the next tap. */
              if (this.dragging) {
                Text(formatTimeUs(this.previewUs))
                  .fontSize(this.style.feedbackFontSize)
                  .fontColor(this.style.feedbackColor)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .backgroundColor('#CC000000').borderRadius(4)
                  .position({ x: this.knobX() - 40, y: -28 })
                  .hitTestBehavior(HitTestMode.None)
              }
            }
            .layoutWeight(1).height(24)
            .margin({ right: this.layout.gapVp })
            .onAreaChange((_o: Area, n: Area) => {
              this.barWidth = n.width as number;
              this.barGlobalX = n.globalPosition.x as number;
            })
            /* Tap-to-seek (2026-12-27): a plain tap never moves the 5 vp PanGesture needs, so
             * before this a tap on the bar did nothing.  ClickEvent.x is the tap's x relative to
             * this Stack's left edge — the same absolute coordinate dragTo wants.  A recognized
             * pan suppresses the click, so the two never double-commit. */
            .onClick((e: ClickEvent) => {
              this.dragTo(e.x);
              if (this.dragging)
                this.dragEnd();
            })
            .gesture(
              PanGesture({ direction: PanDirection.Horizontal })
                .onActionUpdate((e: GestureEvent) => {
                  /* Absolute finger x in the bar, NOT e.offsetX (displacement from gesture
                   * start — feeding that to dragTo seeked every drag to ~0). */
                  if (e.fingerList.length > 0)
                    this.dragTo(e.fingerList[0].globalX - this.barGlobalX);
                })
                .onActionEnd(() => { this.dragEnd(); })
                .onActionCancel(() => { this.dragCancel(); })
            )
            Text(formatTimeUs(this.status.duration_us))
              .fontSize(11).fontColor(this.style.feedbackColor)
          }
          .width('100%').padding({ left: this.layout.hPaddingVp, right: this.layout.hPaddingVp,
            top: 4 })

          Row() {
            /* Left group: play/pause + the next-episode entry (2.3 — rendered ONLY when the
             * host wires onNext; the 联播 mechanism is the host's, the panel adds the button). */
            Row() {
              Button({ type: ButtonType.Circle }) {
                StyleIcon({ glyph: this.state === 2 ? this.style.iconPause : this.style.iconPlay,
                  iconKey: this.state === 2 ? 'iconPause' : 'iconPlay', iconSize: 22 })
              }
                .onClick(() => { if (this.locked) return; this.model.activity(); if (this.callbacks) this.callbacks.onPlayPause(); })
                .backgroundColor(Color.Transparent)
                .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
              if (this.callbacks && this.callbacks.onNext) {
                Button({ type: ButtonType.Circle }) {
                  StyleIcon({ iconKey: 'next', iconSize: 20 })
                }
                  .onClick(() => {
                    if (this.locked) return;
                    this.model.activity();
                    if (this.callbacks && this.callbacks.onNext) this.callbacks.onNext();
                  })
                  .backgroundColor(Color.Transparent)
                  .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
              }
            }
            Blank()
            /* Right group: the SDK's built-in decode chip + the host's quick chips + fullscreen. */
            Row() {
              /* hwdecode-builtin: the SDK's OWN decode chip — out of the box, no host wiring.
               * Usable only at hwStatus 0 (module bundled AND device has hardware decode, probed
               * in aboutToAppear); greyed out otherwise, and a tap then surfaces the reason hint
               * (1 → 未引入硬解SDK, 2 → 当前设备不支持硬解) via onHwUnavailable.  Inline Text reads
               * the @State / @Prop directly so the 开/关 label and grey state refresh on change. */
              Text(this.hwStatus === 0 ? (this.hwDecodeOn ? '硬解·开' : '硬解·关') : '硬解')
                .fontSize(12).fontColor(this.hwStatus === 0 ? Color.White : '#66FFFFFF')
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .backgroundColor(this.style.chipBg)
                .borderRadius(14)
                .opacity(this.hwStatus === 0 ? 1 : 0.5)
                .onClick(() => {
                  if (this.locked) return;
                  this.model.activity();
                  if (this.hwStatus === 0) {
                    if (this.callbacks && this.callbacks.onToggleHwDecode) this.callbacks.onToggleHwDecode();
                  } else {
                    if (this.callbacks && this.callbacks.onHwUnavailable) this.callbacks.onHwUnavailable(this.hwStatus);
                  }
                })
              ForEach(this.quickEntries ?? [], (q: QuickEntry) => {
                Text(q.label)
                  .fontSize(12).fontColor(Color.White)
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .backgroundColor(this.style.chipBg)
                  .borderRadius(14)
                  .margin({ left: this.layout.gapVp })
                  .onClick(() => { if (this.locked) return; this.model.activity(); q.action(); })
              }, (q: QuickEntry) => q.label)
              Button({ type: ButtonType.Circle }) {
                StyleIcon({ glyph: this.style.iconFullscreen, iconKey: 'iconFullscreen', iconSize: 18 })
              }
                .onClick(() => { if (this.locked) return; this.model.activity(); this.fullscreen(); })
                .backgroundColor(Color.Transparent)
                .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
            }
          }
          .width('100%').padding({ left: this.layout.hPaddingVp, right: this.layout.hPaddingVp,
            top: 4, bottom: 8 })
        }
        .width('100%').height('100%')
        .constraintSize({ maxWidth: this.layout.maxContentWidthVp > 0
          ? this.layout.maxContentWidthVp : '100%' })
        /* 5.1 (D-ux1): the gradient scrim replaces the flat '#99000000' — vertical, top/bottom
         * dark → middle transparent; the stops are the typed file-scope array (see SCRIM_STOPS). */
        .linearGradient({ angle: 180, colors: SCRIM_STOPS })
        /* 5.2: the show/hide motion — an opacity transition on the existing structure, enter and
         * exit both (the if(this.visible) mount/unmount keeps its shape; the transition only
         * animates what appears and disappears).  No new gesture verbs: the tap toggle still
         * drives the model, the pixels just catch up smoothly instead of snapping. */
        .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseInOut }))
      }

      /* player-ui-design 2.1 (D-design2): the paused-state center play — a large circular resume
       * button centered over the picture.  The design hides it when playing (bigPlay.toggle(
       * 'hidden', playing)); the gate here is (panel visible && state===Paused), so it rides the
       * panel's visibility and shows only while paused.  Rendering-only — the paused state
       * already flows via the `state` prop — and its tap rides the SAME onPlayPause the bottom
       * row uses.  HitTestMode stays the DEFAULT on purpose: unlike a feedback overlay, this
       * control SHOULD eat the click inside its circle. */
      if (this.visible && this.state === 3) {   /* 3 = PlayerState.Paused */
        Button({ type: ButtonType.Circle }) {
          StyleIcon({ glyph: this.style.iconPlay, iconKey: 'iconPlay', iconSize: 30 })
        }
          .onClick(() => {
            if (this.locked) return;
            this.model.activity();
            if (this.callbacks) this.callbacks.onPlayPause();
          })
          .width(74).height(74)
          .backgroundColor('#6B000000')   /* 2.1 (D3): the design's rgba(0,0,0,.42) + white ring */
          .border({ width: 1.5, color: '#CCFFFFFF' })
          .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseInOut }))
      }

      /* player-ui-design 2.4 (D-design5): the side rail — the lock button moved OUT of the header
       * to a vertical rail on the side, rendered when fullscreen and NOT locked.  Locking hides
       * the overlay (PanelModel.setLocked) and this rail with it; the unlock pill below is the one
       * live control.  Transparent hit-test on the rail container: it positions the button but
       * does not eat the taps the GestureLayer behind needs — only the button consumes. */
      if (this.isFullscreen && !this.locked) {
        Row() {
          Button({ type: ButtonType.Circle }) {
            StyleIcon({ glyph: this.style.iconLock, iconKey: 'iconLock', iconSize: 18 })
          }
            .onClick(() => {
              if (!this.gestureModel) return;
              this.locked = true;
              this.gestureModel.lock();
              this.model.setLocked(true);   /* 2.4: the overlay hides; the unlock pill takes over */
            })
            .backgroundColor('#52000000')
            .size({ width: this.layout.buttonSizeVp, height: this.layout.buttonSizeVp })
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(VerticalAlign.Center)
        .hitTestBehavior(HitTestMode.Transparent)
      }

      /* player-ui-design 2.4 (D-design5): the unlock pill — the ONE live control while locked,
       * centered.  Normal HitTestMode on purpose: it SHOULD eat the click (it is the click).
       * Unlocking restores the overlay (setLocked(false) → show) and the rail returns. */
      if (this.locked) {
        Button({ type: ButtonType.Circle }) {
          StyleIcon({ glyph: this.style.iconUnlock, iconKey: 'iconUnlock', iconSize: 22 })
        }
          .onClick(() => {
            if (!this.gestureModel) return;
            this.locked = false;
            this.gestureModel.unlock();
            this.model.setLocked(false);   /* 2.4: the overlay returns + re-arms */
          })
          .width(56).height(56)
          .backgroundColor('#99000000')
          .border({ width: 1, color: '#80FFFFFF' })
      }
    }
    .width('100%').height('100%')
  }
}
