/*
 * Task 4.1 — PlayerView: the assembled player, so a consumer does not have to assemble one.
 *
 * WHAT THIS REPLACES.  Until now the demo's page carried the whole assembly: the XComponent, the
 * register call, the control panel and its callbacks, the gesture layer, the loading ring, the
 * subtitle view, the RGB fallback image, and the surface lifecycle (task 3.1-3.6's parts).  Every
 * consumer would have copied it, and every copy would be a place for the 4.2 recycling rules to
 * be forgotten.  The component is that assembly, moved.
 *
 * THE CONTRACT — deliberately small, because everything else is this file's business:
 *   src            what to play.  A change re-opens (the old source is stopped first).
 *   streamIndex    the video stream; 0 is the goldens' video stream.
 *   active         the visibility/recycling contract, built in (task 4.2).  false stops and
 *                  RELEASES the surface but keeps the instance, so re-entering re-opens at the
 *                  survived position (task 1.3's clock fix); true re-binds and plays.
 *   autoplay       play as soon as the open lands (default true).
 *   showControls   the panel + gestures + loading + subtitles (default true); false = picture only.
 *   defaultInstance  bind the process-default instance (handle 0) instead of a registry one.
 *                  ONE page can do this (the demo's page is the one: its raw probe buttons drive
 *                  the default instance through the legacy verbs).  Anything that can appear
 *                  more than once (a list) leaves it false — registry instances, the 4.1 path.
 *   callbacks      the host's own reactions (back, fullscreen, state, raw events).  All optional.
 *
 * THREADING (6.3b): the open goes through prepareAsync — the UI thread is never parked on a
 * network source.  The machine's Preparing state is what the loading ring shows.
 *
 * THE FLIP.  Both stacks this project has met (the emulator and the DEL-AL20) present the
 * authored quad V-mirrored unless the renderer flips (measured 2026-12-02 and 2026-12-05 — the
 * demo's setRenderFlip call and the screenshots behind it).  The component states that fact once
 * at startup; a consumer never has to know it.
 */
import native from 'libcyffmpeg.so';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { MediaOptions, PlayerCore, PlayerState, redactUrl } from './PlayerCore';
import { PlayerKernel, PlaybackStatus } from './PlayerKernel';
import { resolveKernel } from './KernelRegistry';
import { PanelModel, ControlPanel, ControlPanelCallbacks, QuickEntry } from './ControlPanel';
import { MenuModel, MenuPanel, MenuEntry } from './MenuPanel';
import { GestureModel, GestureLayer } from './GestureLayer';
import { LoadingModel } from './UiSettings';
import { LoadingIndicator } from './LoadingIndicator';
import { SubtitleModel, SubtitleView } from './Subtitles';
import { UiStyle, resolveUi, uiDefault } from './UiSettings';
import { BreakpointTracker, BreakpointTier, LayoutPanel, layoutFor } from './Breakpoint';
import { attachBreakpoint } from './BreakpointObserver';

const DOMAIN = 0xC123;
const TAG = 'cyplayer';

export interface PlayerViewCallbacks {
  onStateChange?: (state: PlayerState) => void;
  onEvent?: (type: string, code: number, message: string) => void;
  onBack?: () => void;
  onFullscreen?: () => void;
  onCast?: () => void;   /* player-ui-design 2.3 (D-design4): the host's cast mechanism — the
                          * panel's header button fires it; the HAR supplies button + hook only */
  onNext?: () => void;   /* player-ui-polish 2.5 (D3): the host's next-episode mechanism (联播) —
                          * providing it makes the panel's next button appear; the HAR only
                          * forwards the click */
}

/* The host's handle on a view it did not build.  ArkUI components cannot be called into from a
 * parent, so the verbs ride this object the way the panel's callbacks do: the view fills it in,
 * the host calls it.  A host that only uses `src`/`active` never needs it. */
export class PlayerViewController {
  play: () => void = () => {};
  pause: () => void = () => {};
  stop: () => void = () => {};
  seekTo: (targetUs: number) => void = () => {};
  state: () => PlayerState = () => PlayerState.Idle;
  /* player-ui-polish 2.5: the status snapshot for hosts wiring onNext (the next-episode
   * action needs the current position; registry instances cannot read the default-only
   * playbackStatus()).  Same three numbers the panel polls. */
  status: () => PlaybackStatus = () => {
    return { position_us: 0, buffered_us: 0, duration_us: 0 };
  };
  /* 4.5 (D-ux7): the aspect entry's verb — it rides the per-instance SETTINGS channel
   * (4.4's gate routes it: a registry instance's own handle gets setModeH, the owner the
   * legacy setMode).  The host writes into the instance the same way the menu does. */
  setRenderMode: (mode: number) => void = () => {};
  /* The hardwareDecode preference's verb — rides the same per-instance SETTINGS channel
   * (core.setSetting('hardwareDecode', on) -> the kernel routes it to native.setHwDecodeH).
   * PREPARE-TIME: it lands on the next prepare, so a host that wants it visible re-opens the
   * source (stop() then play()) after setting it. */
  setHardwareDecode: (on: boolean) => void = () => {};
  /* Which decode path is live right now (native use_hw): true = hardware, false = software.
   * Read-only observability for a host that shows the effective path beside the preference. */
  hwDecodeActive: () => boolean = () => false;
  /* 6.1: open the menu sheet AT a tab — the quick entries' verb (D-design6's openAt path).  The
   * host's chip calls this; the view fills it with its own MenuModel.openAt. */
  openMenu: (tabIndex: number) => void = () => {};
}

/* The RGB fallback is a PROCESS-level callback with an instance field (native's shape), so the
 * routing table lives here: each view registers its handle, the one installed dispatcher hands
 * the frame to the view that owns it.  Installed once, on the first view. */
let fallbackInstalled: boolean = false;
const fallbackSinks: Map<number, (buffer: ArrayBuffer, w: number, h: number, stride: number) => void> =
  new Map();
let nextViewId: number = 0;

@Component
export struct PlayerView {
  @Prop @Watch('onSrcChanged') src: string = '';
  @Prop streamIndex: number = 0;
  /* Task 5.3: credentials/switch injection for this source, so src can stay clean enough to
   * log and display.  Plain (not @Prop): a host sets it once, next to src. */
  sourceOptions: MediaOptions = {};
  /* 4.3: the host-supplied menu entries — the spec's 更多设置面板（数据驱动）shape: the HOST
   * builds the first level from an array (标题 + 图标 + 点击动作), the view owns the model that
   * renders it.  Plain field (set once, like sourceOptions); null = the menu opens empty until
   * a host fills it (4.5's 画面比例 entry is the demo's first). */
  menuEntries: MenuEntry[] | null = null;
  /* player-ui-design 2.2 (D-design3): the host's quick entries — bottom-row chips (mirroring
   * menuEntries' host-supplied shape).  Plain field, host-set-once; null = no chips. */
  quickEntries: QuickEntry[] | null = null;
  @Prop title: string = '';
  /* player-ui-polish 2.5 (D3): the panel's optional second title line — passed straight through
   * (the design's 第 3 集 · 1080P · 已缓存 82%; '' keeps the single-line look). */
  @Prop subtitle: string = '';
  @Prop autoplay: boolean = true;
  @Prop showControls: boolean = true;
  @Prop defaultInstance: boolean = false;
  @Prop @Watch('onActiveChanged') active: boolean = true;
  /** Optional imperative handle — see PlayerViewController. */
  controller: PlayerViewController | null = null;
  callbacks: PlayerViewCallbacks | null = null;

  @State state: number = PlayerState.Idle as number;
  /* 4.3: the menu's render mirror — MenuModel.open is the authority (the more button's path and
   * the test drive it), this @State is what ArkUI re-renders on. */
  @State menuOpen: boolean = false;
  @State errLine: string = '';
  @State fallbackPix: image.PixelMap | null = null;
  @State showFallback: boolean = false;

  /* Task 3.4 (D4): the kernel option — 'ffmpeg' (the engine, when installed), 'system' (kernel
   * A), or '' / unset (the optionality default: engine when registered, else kernel A). */
  @Prop kernel: string = '';
  /* Resolved once at field-init (the option is a host-set-once choice, like src). */
  private core: PlayerKernel = resolveKernel(this.kernel);
  private ctrl: XComponentController = new XComponentController();
  private panelModel: PanelModel = new PanelModel();
  /* hwdecode-builtin: the decode preference the built-in ControlPanel chip mirrors (@Prop pushed
   * down).  Seeded from the core's hardwareDecode setting in aboutToAppear; the chip's toggle
   * flips it, writes the setting and re-opens to apply (prepare-time). */
  @State hwDecodeOn: boolean = true;
  /* 4.3: the view OWNS the menu model — the more button's dead onMore finally has something to
   * open.  The host supplies entries (menuEntries); the view supplies the model, the open state
   * and the panel step-aside (the panel's tap target is always present and would eat the
   * sheet's taps, so opening the menu hides the panel first). */
  private menu: MenuModel = new MenuModel();
  private gestures: GestureModel = new GestureModel();
  private loading: LoadingModel = new LoadingModel();
  private subs: SubtitleModel = new SubtitleModel();
  private style: UiStyle = resolveUi(uiDefault);
  /* player-ui-polish 3.2 (D4): the sheet's PLACEMENT breakpoint — sm is the bottom sheet
   * (full-width, slide-up), md+ keeps the right-side card (MenuPanel's menuSidePanel branch).
   * The view needs its own tracker because the positioning container lives HERE, not in the
   * panel (the panel reports its shape; the container places it). */
  private bpTracker: BreakpointTracker = new BreakpointTracker();
  @State bpLayout: LayoutPanel = layoutFor('sm');
  private bpDetach: (() => void) | null = null;
  private panelCallbacks: ControlPanelCallbacks | null = null;
  private viewTag: string = 'cyplayer_view_' + (nextViewId++);
  private surfaceId: string = '';
  private surfW: number = 0;
  private surfH: number = 0;
  private disposed: boolean = false;
  /* The source this session was opened with.  `src` can arrive a frame or two after a host's
   * play() (ArkUI propagates @Prop on the next render); without this the old session would play
   * once more before the new source took over — measured 2026-12-05 in the demo page. */
  private openedSrc: string = '';

  aboutToAppear(): void {
    /* The platform fact (see the header) — now through the settings channel (task 3.4/D5): the
     * kernel applies the V-flip to its own handle, so each view flips itself rather than one
     * global call reaching into the native default. */
    this.core.setSetting('renderFlip', true);
    this.installFallbackSink();
    this.core.onStateChange((s: PlayerState) => {
      this.state = s as number;
      /* D-ux4 (4.1): the playback state flows into the panel — while paused, arm() stops
       * scheduling the hide (sticky on); on resume the next activity() re-arms. */
      this.panelModel.setPlaying(s === PlayerState.Playing);
      hilog.info(DOMAIN, TAG, '%{public}s state -> %{public}s', this.viewTag, s.toString());
      if (this.callbacks && this.callbacks.onStateChange)
        this.callbacks.onStateChange(s);
    });
    this.core.onEvent((type: string, code: number, message: string,
                       startUs: number, endUs: number) => {
      if (type === 'prepared') {
        this.loading.setStarting(false);
        if (this.autoplay && this.active)
          this.core.play();
      } else if (type === 'error') {
        this.loading.setStarting(false);
        this.errLine = redactUrl(message);
      } else if (type === 'buffering') {
        this.loading.setBuffering(true);
      } else if (type === 'buffered') {
        this.loading.setBuffering(false);
      } else if (type === 'subtitle-clear') {
        this.subs.clear();
      } else if (type === 'subtitle') {
        this.subs.feed(this.positionUs(), startUs, endUs, message);
      }
      if (this.callbacks && this.callbacks.onEvent)
        this.callbacks.onEvent(type, code, message);
    });
    /* The gesture verbs are this instance's own — the demo's wiring, minus the default-handle
     * assumption.  Brightness is the window's (D11); a host that does not want it leaves the
     * no-op. */
    this.gestures = new GestureModel({
      seekTo: (targetUs: number) => { this.core.seek(targetUs); },
      setVolume: (vol: number) => { this.core.setVolume(vol); },
      setBrightness: (level: number) => { void level; },
      panelTap: () => { this.panelModel.tap(); },
      doubleTap: () => { this.togglePlayPause(); },
      setSpeed: (rate: number) => { this.core.setSpeed(rate); },   /* 3.2 (D-ux6): the long-press
                                                                    * boost rides the kernel's
                                                                    * own speed verb */
      panelActivity: () => { this.panelModel.activity(); },        /* 3.4 (D-ux5): a zone tap
                                                                    * re-arms the panel, no flash */
    });
    this.style = resolveUi(uiDefault);
    /* 3.2 (D4): the placement tracker — same attach pattern the panels use. */
    this.bpLayout = this.bpTracker.layout;
    this.bpTracker.onTierChange = (_t: BreakpointTier, l: LayoutPanel) => { this.bpLayout = l; };
    const bpCtx = this.getUIContext().getHostContext();
    if (bpCtx) {
      attachBreakpoint(bpCtx, this.bpTracker).then((d: () => void) => { this.bpDetach = d; });
    }
    /* 4.3: host entries land in the owned model; the open state mirrors into @State so the
     * sheet re-renders whether the open came from the more button or from a leaf action
     * closing the menu (MenuPanel's row onClick calls toggleOpen too).
     * player-ui-polish 3.2: the step-aside/restore lives HERE so EVERY open path (onMore,
     * openAt via a quick entry, controller.openMenu) hides the panel, and every close path
     * (leaf fire, head close, mask tap) restores it. */
    if (this.menuEntries)
      this.menu.setEntries(this.menuEntries);
    this.menu.onOpenChange = (o: boolean) => {
      this.menuOpen = o;
      if (o)
        this.panelModel.hide();
      else
        this.panelModel.show();
    };
    this.panelCallbacks = {
      onPlayPause: () => { this.togglePlayPause(); },
      onBack: () => { if (this.callbacks && this.callbacks.onBack) this.callbacks.onBack(); },
      onMore: () => {
        /* 4.3: the dead end is wired.  Toggle the owned model; opening hides the panel so the
         * sheet's rows receive taps (the panel's tap target Column is always present and sits
         * over the sheet's area otherwise).  The mirror rides onOpenChange; menuOpen re-renders. */
        this.menu.toggleOpen();
        hilog.info(DOMAIN, TAG, '%{public}s onMore -> open=%{public}s entries=%{public}d',
          this.viewTag, this.menu.open.toString(), this.menu.entries.length);
        if (this.menu.open)
          this.panelModel.hide();
      },
      onScreenshot: () => { this.saveShot(); },
      onReplay: () => { this.replay(); },
      onCast: () => { if (this.callbacks && this.callbacks.onCast) this.callbacks.onCast(); },
      /* hwdecode-builtin: the built-in chip's hooks — the toggle writes the preference and
       * re-opens to apply it; a greyed-out tap surfaces the "未引入硬解SDK" hint. */
      onToggleHwDecode: () => { this.toggleHwDecode(); },
      onHwUnavailable: (reason: number) => { this.toast(reason === 1 ? '未引入硬解SDK' : '当前设备不支持硬解'); },
    };
    /* hwdecode-builtin: seed the chip's 开/关 label from the core's preference (default true). */
    this.hwDecodeOn = this.core.setting('hardwareDecode') as boolean;
    /* player-ui-polish 2.5 (D3): the next entry is conditional — ControlPanel renders the
     * button only when onNext exists, so it is wired only when the host supplies one. */
    if (this.callbacks && this.callbacks.onNext && this.panelCallbacks) {
      this.panelCallbacks.onNext = () => {
        if (this.callbacks && this.callbacks.onNext) this.callbacks.onNext();
      };
    }
    /* Fullscreen (2026-12-22): forward the host's own fullscreen reaction.  ControlPanel calls
     * the host callback when it exists and falls back to the in-library orientation toggle when
     * it does not — unconditionally wiring this would take the fallback away from every host
     * that never supplied one. */
    if (this.callbacks && this.callbacks.onFullscreen && this.panelCallbacks) {
      this.panelCallbacks.onFullscreen = () => {
        if (this.callbacks && this.callbacks.onFullscreen) this.callbacks.onFullscreen();
      };
    }
    if (this.controller) {
      this.controller.play = () => { this.playOrOpen(); };
      this.controller.pause = () => { this.core.pause(); };
      this.controller.stop = () => { this.close(); };
      this.controller.seekTo = (targetUs: number) => { this.core.seek(targetUs); };
      this.controller.state = () => { return this.core.getState(); };
      this.controller.status = () => { return this.core.status(); };
      /* 4.5 (D-ux7): the aspect entry's verb — the settings channel, so 4.4's gate routes it
       * (registry instance -> its own handle; owner -> the legacy verb). */
      this.controller.setRenderMode = (mode: number) => { this.core.setSetting('renderMode', mode); };
      /* The decode-mode entry's verb — the settings channel, prepare-time (see the controller). */
      this.controller.setHardwareDecode = (on: boolean) => { this.core.setSetting('hardwareDecode', on); };
      this.controller.hwDecodeActive = () => { return native.isHwDecodeActive(this.core.handle); };
      /* 6.1: the quick entries' open-the-sheet verb — the host's chip calls this to open the menu
       * with that tab already selected (the menu's own openAt; see MenuPanel's visibility sync). */
      this.controller.openMenu = (tabIndex: number) => { this.menu.openAt(tabIndex); };
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.close();
    this.core.destroy();
    fallbackSinks.delete(this.core.handle);
    this.core.onStateChange(() => {});
    this.core.onEvent(() => {});
    this.bpTracker.onTierChange = null;
    if (this.bpDetach) {
      this.bpDetach();
      this.bpDetach = null;
    }
  }

  /* The open/close edges — the only two places the instance is touched. */

  private onSurfaceLoad(): void {
    try {
      const rect = this.ctrl.getXComponentSurfaceRect();
      this.surfaceId = this.ctrl.getXComponentSurfaceId();
      this.surfW = rect.surfaceWidth;
      this.surfH = rect.surfaceHeight;
    } catch (e) {
      this.errLine = 'surface not ready: ' + (e as Error).message;
      return;
    }
    this.open();
  }

  /* Surface resize sync (fullscreen / rotation / window resize, 2026-12-22): the renderer was
   * attached with the surface's size at bind time; when the XComponent's area changes the
   * renderer must be told the new pixel size, or the picture stays at the old size in a corner
   * of the grown surface (measured on the emulator).  The controller's surface rect is the px
   * truth (the same source bind uses); the two settle timers cover the rotation's transition
   * frames where the rect still reports the old size. */
  private syncSurfaceSize(): void {
    if (!this.surfaceId || this.disposed)
      return;
    try {
      const rect = this.ctrl.getXComponentSurfaceRect();
      if (rect.surfaceWidth > 0 && rect.surfaceHeight > 0 &&
          (rect.surfaceWidth !== this.surfW || rect.surfaceHeight !== this.surfH)) {
        this.surfW = rect.surfaceWidth;
        this.surfH = rect.surfaceHeight;
        this.core.resizeSurface(this.surfW, this.surfH);
        hilog.info(DOMAIN, TAG, '%{public}s surface resized %{public}dx%{public}d',
          this.viewTag, this.surfW, this.surfH);
      }
    } catch (e) {
      /* the surface is not ready yet — onLoad's open binds with the fresh rect */
    }
  }

  /* Bind (if needed) then open.  A re-entry after `active` went false binds a fresh render
   * context and re-opens the SAME source — prepare's own rule keeps the survived position when
   * the URL matches (task 1.3 / playback.c). */
  private open(): void {
    if (this.disposed || !this.active || !this.src || !this.surfaceId)
      return;
    if (this.state !== PlayerState.Idle as number)
      return;
    try {
      if (this.defaultInstance) {
        native.registerXComponent(this.surfaceId, this.surfW, this.surfH);
      } else {
        this.core.bind(this.surfaceId, this.surfW, this.surfH);
      }
      /* The fallback routing is the process's; every view (the default one included — its
       * handle is 0) registers the sink that draws its own frames. */
      fallbackSinks.set(this.core.handle,
        (buf: ArrayBuffer, w: number, h: number, stride: number) => { this.showFallbackFrame(buf, w, h, stride); });
    } catch (e) {
      this.errLine = 'bind failed: ' + (e as Error).message;
      return;
    }
    this.errLine = '';
    this.openedSrc = this.src;
    this.loading.setStarting(true);
    if (!this.core.prepareAsync(this.src, this.streamIndex, this.sourceOptions))
      this.loading.setStarting(false);
  }

  private close(): void {
    this.core.stop();
    this.core.unbind();
    if (this.state === PlayerState.Stopped as number)
      this.core.reset();
    this.loading.setStarting(false);
    this.loading.setBuffering(false);
    this.subs.clear();
    this.showFallback = false;
    if (this.fallbackPix) {
      this.fallbackPix.release();
      this.fallbackPix = null;
    }
  }

  private onActiveChanged(): void {
    if (this.active) {
      if (this.surfaceId)
        this.open();
    } else {
      this.close();
    }
  }

  /* A new source is a new session: the old one is stopped (which frees the demuxer), the
   * machine reset, and the open re-issued.  prepare's own "different URL resets the survived
   * position" rule (playback.c) is what makes the position not bleed across. */
  private onSrcChanged(): void {
    if (this.state !== PlayerState.Idle as number) {
      this.close();
      this.core.reset();
    }
    if (this.surfaceId && this.active)
      this.open();
  }

  private togglePlayPause(): void {
    const s = this.core.getState();
    if (s === PlayerState.Playing)
      this.core.pause();
    else if (s === PlayerState.Paused)
      this.core.resume();
    else if (s === PlayerState.Prepared)
      this.core.play();
  }

  /* The controller's play: from Idle it means "open (and play when the open lands)", from
   * Prepared/Playing/Paused it is the state machine's own edge.  A stopped-but-not-reset
   * instance goes back through reset first — the machine has no shortcut for it. */
  private playOrOpen(): void {
    const s = this.core.getState();
    /* The host may set `src` and call play in the same tick; the child sees the new value a
     * render later.  A session whose source is not this.src is stale — replace it, do not play
     * it (measured 2026-12-05: the demo played the previous local sample for 180 ms). */
    if (this.openedSrc !== this.src && s !== PlayerState.Idle) {
      this.close();
      this.core.reset();
      this.open();
      return;
    }
    if (s === PlayerState.Idle) {
      this.open();
      return;
    }
    if (s === PlayerState.Stopped || s === PlayerState.Completed || s === PlayerState.Error) {
      /* close() first: native's default slot stays owned until stop() (measured 2026-12-22:
         ticking 播放 at EOF answered "the default instance is already live"). */
      this.close();
      this.core.reset();
      this.open();
      return;
    }
    this.togglePlayPause();
  }

  private replay(): void {
    this.core.stop();
    this.core.reset();
    this.open();
  }

  /* hwdecode-builtin: the built-in decode chip's toggle.  Writes the hardwareDecode preference
   * and re-opens to apply it (the preference is prepare-time — prepare_core reads it).  A registry
   * instance resumes its survived position on the same URL; the default slot restarts from 0.
   * Before anything is opened (Idle) it only records the preference.  The toast is honest about
   * kernel A (AVPlayer manages its own decode path — the preference is recorded, not applied). */
  private toggleHwDecode(): void {
    const on = !this.hwDecodeOn;
    this.hwDecodeOn = on;
    this.core.setSetting('hardwareDecode', on);
    const kernelApplies = this.core.capabilities().hardwareDecode;
    if (this.core.getState() === PlayerState.Idle) {
      this.toast(on ? '硬解优先（播放时生效）' : '软解（播放时生效）');
      return;
    }
    this.close();
    this.playOrOpen();
    this.toast(kernelApplies ? (on ? '已切换为硬解优先' : '已切换为软解')
      : '当前内核自管解码，偏好已记录（对 FFmpeg 内核生效）');
  }

  private toast(msg: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 1500 });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'toast unavailable: %{public}s', String(e));
    }
  }

  private positionUs(): number {
    return this.core.status().position_us;
  }

  private async saveShot(): Promise<void> {
    try {
      const shot = await this.core.screenshot();
      hilog.info(DOMAIN, TAG, '%{public}s screenshot %{public}dx%{public}d (%{public}d bytes)',
        this.viewTag, shot.width, shot.height, shot.buffer.byteLength);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '%{public}s screenshot failed: %{public}s', this.viewTag, (e as Error).message);
    }
  }

  /* The fallback frame — the demo's PixelMap path, per instance (D4: ArkUI Image + PixelMap). */
  private showFallbackFrame(buf: ArrayBuffer, w: number, h: number, stride: number): void {
    try {
      let data = buf;
      if (stride !== w * 4) {
        data = new ArrayBuffer(w * 4 * h);
        const dst = new Uint8Array(data);
        for (let y = 0; y < h; y++)
          dst.set(new Uint8Array(buf, y * stride, w * 4), y * w * 4);
      }
      const pm = image.createPixelMapSync(data, {
        size: { width: w, height: h },
        pixelFormat: image.PixelMapFormat.RGBA_8888,
      });
      if (this.fallbackPix)
        this.fallbackPix.release();
      this.fallbackPix = pm;
      this.showFallback = true;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'fallback PixelMap failed: %{public}s', (e as Error).message);
    }
  }

  private installFallbackSink(): void {
    if (fallbackInstalled)
      return;
    fallbackInstalled = true;
    native.setRgbFallbackCallback((buf: ArrayBuffer, w: number, h: number, stride: number,
                                   instance: number) => {
      const sink = fallbackSinks.get(instance);
      if (sink)
        sink(buf, w, h, stride);
    });
  }

  build() {
    Stack() {
      XComponent({ id: this.viewTag, type: XComponentType.SURFACE, controller: this.ctrl })
        .onLoad(() => { this.onSurfaceLoad(); })
        .onDestroy(() => { this.close(); })
        .onAreaChange((oldValue: Area, newValue: Area) => {
          void oldValue;
          void newValue;
          /* 2026-12-22: only after the surface exists — onLoad's open owns the first bind. */
          if (this.surfaceId) {
            setTimeout(() => { this.syncSurfaceSize(); }, 60);
            setTimeout(() => { this.syncSurfaceSize(); }, 400);
          }
        })
        .width('100%')
        .height('100%')

      if (this.showControls) {
        GestureLayer({ model: this.gestures, style: this.style })
        ControlPanel({ model: this.panelModel, title: this.title, subtitle: this.subtitle,
          state: this.state, hwDecodeOn: this.hwDecodeOn,
          callbacks: this.panelCallbacks, style: this.style, gestureModel: this.gestures,
          quickEntries: this.quickEntries, statusOf: () => { return this.core.status(); } })
        /* player-ui-polish 3.2 (D4): the sheet is a real bottom sheet now — the mask eats the
         * outside taps (closing on click), the container places the sheet (sm: bottom full-
         * width slide-up; md+: the right-side card, opacity only), and the if-mount drives the
         * enter/exit transitions (the old Visibility switch could not animate).  The menu rides
         * ABOVE the panel in the Stack; opening hides the panel (onOpenChange), closing
         * restores it. */
        if (this.menuOpen) {
          Column()
            .width('100%').height('100%')
            .backgroundColor('#8C000000')
            .onClick(() => { this.menu.toggleOpen(); })
            .transition(TransitionEffect.OPACITY.animation({ duration: 250, curve: Curve.EaseInOut }))
          Column() {
            MenuPanel({ model: this.menu, visible: this.menuOpen, style: this.style })
          }
          .width('100%').height('100%')
          .justifyContent(this.bpLayout.menuSidePanel ? FlexAlign.Center : FlexAlign.End)
          .alignItems(this.bpLayout.menuSidePanel ? HorizontalAlign.End : HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.Transparent)
          .transition(this.bpLayout.menuSidePanel
            ? TransitionEffect.OPACITY.animation({ duration: 250, curve: Curve.EaseInOut })
            : TransitionEffect.translate({ y: '100%' })
              .animation({ duration: 300, curve: Curve.EaseInOut }))
        }
        LoadingIndicator({ model: this.loading, style: this.style })
        SubtitleView({ model: this.subs })
      }

      if (this.showFallback && this.fallbackPix) {
        Image(this.fallbackPix)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
      }

      if (this.errLine.length > 0) {
        Text(this.errLine)
          .fontSize(11)
          .fontColor('#FFD0D0')
          .backgroundColor('#99000000')
          .padding(4)
          .position({ x: 4, y: 4 })
      }
    }
    .width('100%')
    .height('100%')
    .clip(true)
  }
}
