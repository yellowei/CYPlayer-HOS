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
import { PlayerKernel } from './PlayerKernel';
import { resolveKernel } from './KernelRegistry';
import { PanelModel, ControlPanel, ControlPanelCallbacks } from './ControlPanel';
import { GestureModel, GestureLayer } from './GestureLayer';
import { LoadingModel } from './UiSettings';
import { LoadingIndicator } from './LoadingIndicator';
import { SubtitleModel, SubtitleView } from './Subtitles';
import { UiStyle, resolveUi, uiDefault } from './UiSettings';

const DOMAIN = 0xC123;
const TAG = 'cyplayer';

export interface PlayerViewCallbacks {
  onStateChange?: (state: PlayerState) => void;
  onEvent?: (type: string, code: number, message: string) => void;
  onBack?: () => void;
  onFullscreen?: () => void;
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
  @Prop title: string = '';
  @Prop autoplay: boolean = true;
  @Prop showControls: boolean = true;
  @Prop defaultInstance: boolean = false;
  @Prop @Watch('onActiveChanged') active: boolean = true;
  /** Optional imperative handle — see PlayerViewController. */
  controller: PlayerViewController | null = null;
  callbacks: PlayerViewCallbacks | null = null;

  @State state: number = PlayerState.Idle as number;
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
  private gestures: GestureModel = new GestureModel();
  private loading: LoadingModel = new LoadingModel();
  private subs: SubtitleModel = new SubtitleModel();
  private style: UiStyle = resolveUi(uiDefault);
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
    this.panelCallbacks = {
      onPlayPause: () => { this.togglePlayPause(); },
      onBack: () => { if (this.callbacks && this.callbacks.onBack) this.callbacks.onBack(); },
      onMore: () => { /* the data-driven menu is the host's (3.3's model, 4.1 keeps it out) */ },
      onScreenshot: () => { this.saveShot(); },
      onReplay: () => { this.replay(); },
    };
    if (this.controller) {
      this.controller.play = () => { this.playOrOpen(); };
      this.controller.pause = () => { this.core.pause(); };
      this.controller.stop = () => { this.close(); };
      this.controller.seekTo = (targetUs: number) => { this.core.seek(targetUs); };
      this.controller.state = () => { return this.core.getState(); };
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.close();
    this.core.destroy();
    fallbackSinks.delete(this.core.handle);
    this.core.onStateChange(() => {});
    this.core.onEvent(() => {});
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
        .width('100%')
        .height('100%')

      if (this.showControls) {
        GestureLayer({ model: this.gestures, style: this.style })
        ControlPanel({ model: this.panelModel, title: this.title, state: this.state,
          callbacks: this.panelCallbacks, style: this.style, gestureModel: this.gestures,
          isFullscreen: false,
          statusOf: () => { return this.core.status(); } })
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
