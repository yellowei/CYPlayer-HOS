/*
 * Demo page — task 1.3's blank page plus task 1.2's two probes.
 *
 * The probe fields are editable rather than hardcoded on purpose: the device half of 1.2
 * is "the log shows both outputs", and that needs a real share on the tester's network.
 * Recompiling to change a server name is not a verification harness.
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { router } from '@kit.ArkUI';
import { CYPLAYER_SCAFFOLD, avVersion, depsReport, smbProbe, DepsReport, SmbProbeResult,
  registerXComponent, playVideo, setMode, stopVideo, setRgbFallbackCallback, setRenderFlip,
  audioSpike, AudioSpikeResult, setSpeed, clocks, ClocksResult,
  RENDER_MODE_LETTERBOX, RENDER_MODE_CROPFILL, RENDER_MODE_STRETCH,
  PlayerCore, PlayerState, PanelModel, ControlPanel, ControlPanelCallbacks,
  BreakpointTracker, BreakpointTier, LayoutPanel, layoutFor, attachBreakpoint,
  GestureModel, UiStyle, resolveUi, uiDefault, LoadingModel, LoadingIndicator,
  SubtitleModel, SubtitleView, selectSubtitleTrack, playbackStatus,
  screenshot, ScreenshotResult } from '@cy/harmonyos-player';

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

@Entry
@Component
struct Index {
  @State scaffold: boolean = CYPLAYER_SCAFFOLD;
  @State ffmpeg: string = '(not probed)';
  @State deps: string = '(not probed)';
  @State probeOut: string = '(not probed)';
  @State audioOut: string = '(not probed)';
  /* Defaults now point at a real, reachable target — the fields are still editable, but
   * on a 2 GB emulator guest the input method gets killed (measured: ImsaKit OnImeDied),
   * so typing is not a reliable path here.  smbProbe exercises the AVIO bridge
   * (connect/auth/open/read/AVSEEK_SIZE) and never reaches a demuxer, so the file's first
   * 16 bytes and its exact size are the checkable part — probe.bin (arbitrary bytes, written
   * 2026-10-21) and test.mp4 (the reference project's own file, a real ftypisom container,
   * 20955211 bytes) are both in the share and both were predicted in advance before running.
   *
   * The user is the interactive account of the box acting as the server, not 'guest':
   * measured 2026-10-21, the built-in Guest is disabled here (error 1331, "this account is
   * currently disabled"), and a blank password cannot authenticate over the network at all
   * because LimitBlankPasswordUse=1 restricts local blank passwords to console logon — the
   * host's own 'net use' succeeding proves nothing there, it reuses the interactive token.
   * So the password below is the tester's to fill in, and it is the one value that must not
   * be committed; on 2026-10-21 it was set as the default for the run and reverted after. */
  /* The bed MOVED to this Mac 2026-11-07 (the Windows box at .208 is off): GUI share point
   * "share" → ~/cyplayer-smb-share, account mickey (the CLI-set accounts here carry no NTLM
   * hash — only the GUI-configured one authenticates).  The rtmp/rtsp cases point at the Mac's
   * closed ports — a connection-refused answer is the connection-class proof that the protocols
   * are compiled in (an uncompiled one answers "Protocol not found"). */
  @State server: string = '192.168.50.20';
  @State share: string = 'share';
  @State remotePath: string = 'test.mp4';
  @State user: string = 'mickey';
  @State password: string = '';
  /* Task 5.3: the protocol one-click regression's editable cases (the 1.2 rule: the tester's
   * sources, not panel constants; the password above is the tester's to fill). */
  @State regHttps: string = 'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/ForBiggerBlazes.mp4';
  @State regRtmp: string = 'rtmp://192.168.50.20/live/test';
  @State regRtsp: string = 'rtsp://192.168.50.20/live/test';
  @State regOut: string = '(idle)';

  /* Task 2.4's verification surface.  The path is inside the app sandbox (the golden pushed with
   * hdc file send); the picture on screen is the test — the probe proved this emulator
   * rasterizes for real, so the screenshots compare against the reference tool's own extracted
   * frames.  The controller hands the native handle to registerXComponent in onLoad. */
  private xcController: XComponentController = new XComponentController();
  /* Empty = the shipped sample (golden.mp4, copied into the sandbox on first Play).  The app's
   * own view of its sandbox is /data/storage/el2/base/... — the /data/app/el2/100/base/<bundle>
   * spelling is the host's mount of the same directory and does NOT open from inside the app
   * (measured: ENOENT), so the sample path is built from filesDir, never typed. */
  @State playPath: string = '';
  @State playStream: number = 0;   /* golden.mp4's video stream — see tests/golden/expected.json */
  @State playMode: number = RENDER_MODE_LETTERBOX;
  @State playOut: string = '(not started)';
  /* Task 2.5's RGB fallback display (D4: ArkUI Image + PixelMap).  The native bridge calls the
   * callback per fallback frame; the PixelMap here is what the Image component shows. */
  @State fallbackPix: image.PixelMap | null = null;
  @State showFallback: boolean = false;

  /* Task 2.6's sync sampler: every 15 s during playback, log both clocks and their diff.
   * The 10-minute 2x run parses these SYNC lines from hilog and asserts |diff| < 100 ms
   * throughout — the spec's number, measured automatically. */
  /* Task 3.1's control panel over the surface.  The panel path drives PlayerCore (the state
   * machine, D9); the buttons above stay the raw-native probes they have always been.  The
   * callbacks are assigned in aboutToAppear — ArkTS field initializers that close over `this`
   * are the kind of thing that reads fine and compiles wrong. */
  private core: PlayerCore = new PlayerCore();
  private panelModel: PanelModel = new PanelModel();
  private panelCallbacks: ControlPanelCallbacks | null = null;
  @State panelState: number = PlayerState.Idle as number;
  /* Task 3.4's live breakpoint readout — the four form factors the spec's 响应式布局 bar names
   * cannot all be this emulator (it is a phone, so it shows sm), but on a fold-open, a tablet
   * or a 2in1 this line moves the moment the window does, and the panels reflow with it. */
  private bpTracker: BreakpointTracker = new BreakpointTracker();
  @State bpLine: string = 'bp: (not attached)';
  /* Task 3.5's human surface for 设置自定义图标/颜色后 UI 呈现一致: the demo sets a custom play
   * icon (the panel below draws it — the verification bar, on screen), wires the loading
   * indicator to the native buffering edges, and hosts the lock button's gesture model. */
  private demoGestures: GestureModel = new GestureModel();
  private loadingModel: LoadingModel = new LoadingModel();
  private subModel: SubtitleModel = new SubtitleModel();   /* task 3.6's display end */
  @State panelStyle: UiStyle = resolveUi(uiDefault);

  /* The subtitle feed needs "where am I now" — the bridge's own number (the panel polls the
   * same one).  -1 (not running) reads as the top for the model's window math. */
  private corePositionUs(): number {
    const p = playbackStatus().position_us;
    return p < 0 ? 0 : p;
  }

  private panelPlayPause(): void {
    const s = this.core.getState();
    if (s === PlayerState.Playing as number)
      this.core.pause();
    else if (s === PlayerState.Paused as number)
      this.core.resume();
    else if (s === PlayerState.Prepared as number)
      this.core.play();
    else if (s === PlayerState.Idle as number) {
      if (this.core.prepare(this.ensureSample(), this.playStream))
        this.core.play();
    }
  }

  private panelReplay(): void {
    /* Completed -> reset -> prepare -> play — the machine's own edges, no bypass. */
    this.core.reset();
    if (this.core.prepare(this.ensureSample(), this.playStream))
      this.core.play();
  }

  private async panelScreenshot(): Promise<void> {
    /* Task 5.5 (spec 截图): the panel's entry answers the current frame — the live render
     * path's answer (GL readback or the fallback's last delivery).  The demo saves it under
     * filesDir so the tester can eyeball it; the log line is the record. */
    try {
      const shot: ScreenshotResult = await screenshot(0);
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const path = ctx.filesDir + '/shot.png';
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, shot.buffer as ArrayBuffer);
      fs.closeSync(file.fd);
      hilog.info(DOMAIN, TAG, 'panel: screenshot %{public}dx%{public}d -> %{public}s',
        shot.width, shot.height, path);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'panel: screenshot failed: %{public}s', (e as Error).message);
    }
  }

  private syncTimer: number = -1;
  private startSyncSampler() {
    if (this.syncTimer >= 0)
      return;
    this.syncTimer = setInterval(() => {
      const c: ClocksResult = clocks();
      if (c.audio_us >= 0 && c.video_us >= 0)
        hilog.info(DOMAIN, TAG, 'SYNC audio=%{public}d video=%{public}d diff=%{public}d',
          c.audio_us, c.video_us, c.audio_us - c.video_us);
    }, 15000);
  }
  private stopSyncSampler() {
    if (this.syncTimer >= 0) {
      clearInterval(this.syncTimer);
      this.syncTimer = -1;
    }
  }

  aboutToAppear() {
    /* The authored quad comes out V-mirrored on BOTH stacks the demo has met: the emulator
     * (measured 2026-12-02: the fixture's gradient strip landed at rows 28..60 of a 320x240
     * crop, 180..211 on the reference) and the DEL-AL20 (measured 2026-12-05: the same strip
     * sat at the TOP of the surface, the "2" came out upside down — a screen capture of the
     * real device, not a readback).  The earlier "the device is upright as authored" reading
     * came from a glReadPixels diag that measured the READBACK's row order, not the screen;
     * the screen is the thing the user sees, so the demo asks for the flip on every target.
     * Handle 0 — the demo is the default instance. */
    setRenderFlip(0, true);
    this.core.onStateChange((s: PlayerState) => { this.panelState = s as number; });
    this.core.onEvent((type: string, code: number, message: string,
                       startUs: number, endUs: number) => {
      if (type === 'buffering')
        this.loadingModel.setBuffering(true);
      else if (type === 'buffered')
        this.loadingModel.setBuffering(false);
      else if (type === 'subtitle-clear')
        this.subModel.clear();
      else if (type === 'subtitle')
        this.subModel.feed(this.corePositionUs(), startUs, endUs, message);
    });
    this.core.setSetting('iconPlay', '🎬');   /* the custom icon the verification bar asks for */
    this.panelStyle = resolveUi((k: string) => this.core.setting(k));
    this.bpLine = 'bp: ' + this.bpTracker.tier + ' menu:' +
      (this.bpTracker.layout.menuSidePanel ? 'side' : 'sheet') + ' btn:' +
      this.bpTracker.layout.buttonSizeVp + ' pad:' + this.bpTracker.layout.hPaddingVp;
    this.bpTracker.onTierChange = (t: BreakpointTier, l: LayoutPanel) => {
      this.bpLine = 'bp: ' + t + ' menu:' + (l.menuSidePanel ? 'side' : 'sheet') + ' btn:' +
        l.buttonSizeVp + ' pad:' + l.hPaddingVp;
      hilog.info(DOMAIN, TAG, 'reflow: %{public}s', this.bpLine);
    };
    const bpCtx = this.getUIContext().getHostContext();
    if (bpCtx)
      attachBreakpoint(bpCtx, this.bpTracker);
    this.panelCallbacks = {
      onPlayPause: () => { this.panelPlayPause(); },
      /* Back / more / screenshot: the spec's panel entries exist NOW (控制面板 requirement);
       * the actions land with their tasks — 3.3's data-driven menu, 3.5's screenshot.  The
       * demo logs the tap so the entry's reachability is verifiable today. */
      onBack: () => { hilog.info(DOMAIN, TAG, 'panel: back (lands with 3.x)'); },
      onMore: () => { hilog.info(DOMAIN, TAG, 'panel: more entry (the panel itself is 3.3)'); },
      onScreenshot: () => { this.panelScreenshot(); },
      onReplay: () => { this.panelReplay(); },
      /* onFullscreen left unset — the panel performs D11's window flip itself. */
    };
    setRgbFallbackCallback((buf: ArrayBuffer, w: number, h: number, stride: number,
                            instance: number) => {
      void instance;   /* task 4.1: the routing field — the demo is the default instance */
      try {
        /* InitializationOptions has no stride field — createPixelMapSync wants packed rows.
         * The native side's dst stride is w*4 (playback.c's swscale), so the buffer usually
         * already is packed; repack the rows when it isn't. */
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
          this.fallbackPix.release();   /* fire-and-forget — the fallback path, test rates */
        this.fallbackPix = pm;
        this.showFallback = true;
        hilog.info(DOMAIN, TAG, 'fallback frame %{public}dx%{public}d stride %{public}d',
          w, h, stride);
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'fallback PixelMap failed: %{public}s', (e as Error).message);
      }
    });
  }

  /* The demo ships its sample (golden.mp4 in rawfile — the canonical golden, the one
   * tests/golden/expected.json's baseline was generated from); the first Play copies it into the
   * sandbox so the native side gets a plain path.  A typed path is used as-is — the tester's own
   * file is theirs to place. */
  private ensureSample(): string {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let name = 'golden.mp4';
    if (this.playPath) {
      /* A bare rawfile name (e.g. 'rgbmov.mov' — the constructed non-YUV source) = a shipped
       * sample; a path with slashes is used as-is. */
      if (!this.playPath.includes('/'))
        name = this.playPath;
      else
        return this.playPath;
    }
    const dst = ctx.filesDir + '/' + name;
    if (!fs.accessSync(dst)) {
      const data = ctx.resourceManager.getRawFileContentSync(name);
      const fd = fs.openSync(dst, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      fs.writeSync(fd.fd, data.buffer);
      fs.closeSync(fd);
      hilog.info(DOMAIN, TAG, 'copied rawfile %{public}s -> %{public}s', name, dst);
    }
    return dst;
  }

  /* Task 5.3: the protocol one-click regression (the spec's 全清单在 demo 一键回归).  The demo
   * IS the harness — the tester fills the fields and taps.  Each case: open, play, 3 s, report
   * the clock, stop; failures report and the run moves on.  The automated mirror is
   * ProtocolRegression.test.ets (there the smbp case needs the pushed credential file; here the
   * password field is the tester's). */
  private sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
  }

  private async regLeg(name: string, url: string): Promise<void> {
    try {
      playVideo(url, this.playStream, this.playMode);
      await this.sleep(3000);
      const pos = playbackStatus().position_us;
      this.regOut = name + ': position ' + pos + ' us';
      hilog.info(DOMAIN, TAG, '5.3 demo %{public}s: %{public}s', name, this.regOut);
      stopVideo();
    } catch (e) {
      this.regOut = name + ' FAILED: ' + (e as Error).message;
      hilog.warn(DOMAIN, TAG, '5.3 demo %{public}s: %{public}s', name, this.regOut);
    }
    await this.sleep(500);
  }

  private async protocolRegression(): Promise<void> {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    /* Stage the HLS family (the 2.1 lesson: the master opens its playlists by relative name —
     * staging only the master reports ZERO streams and reads like a demuxer bug). */
    const hls = ['golden.m3u8', 'high.m3u8', 'high0.m4s', 'high1.m4s', 'high2.m4s', 'high3.m4s',
      'init_0.mp4', 'init_1.mp4', 'low.m3u8', 'low0.m4s', 'low0.vtt', 'low1.m4s', 'low1.vtt',
      'low2.m4s', 'low2.vtt', 'low3.m4s', 'low3.vtt', 'low_vtt.m3u8'];
    for (const n of hls) {
      const dst = ctx.filesDir + '/' + n;
      if (!fs.accessSync(dst)) {
        const data = ctx.resourceManager.getRawFileContentSync(n);
        const file = fs.openSync(dst, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
        fs.writeSync(file.fd, data.buffer);
        fs.closeSync(file.fd);
      }
    }
    await this.regLeg('local', ctx.filesDir + '/golden.mp4');
    await this.regLeg('hls', ctx.filesDir + '/golden.m3u8');
    await this.regLeg('https', this.regHttps);
    await this.regLeg('rtmp', this.regRtmp);
    await this.regLeg('rtsp', this.regRtsp);
    const cred = this.user ? this.user + (this.password ? ':' + this.password : '') + '@' : '';
    await this.regLeg('smbp', 'smbp://' + cred + this.server + '/' + this.share + '/' + this.remotePath);
    await this.regLeg('smb-old(expect the smbp hint)', 'smb://' + this.server + '/' + this.share + '/' + this.remotePath);
    this.regOut = 'regression done — see the log';
    hilog.info(DOMAIN, TAG, '5.3 demo: one-click regression complete');
  }

  build() {
    Scroll() {
    Column({ space: 8 }) {
      Text('CYPlayer scaffold')
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
      Text('HAR import OK: ' + this.scaffold)
        .fontSize(14)
      Text(this.bpLine)
        .fontSize(14)

      Divider().margin({ top: 8, bottom: 8 })

      /* Task 4.3: the demo list page — the integrator's play-on-enter/stop-on-leave policy
       * through the visibility events (the source project's 主打场景). */
      Button('list demo — the 主打场景')
        .onClick(() => { router.pushUrl({ url: 'pages/ListDemo' }); })

      Button('avVersion()')
        .onClick(() => {
          this.ffmpeg = avVersion();
          hilog.info(DOMAIN, TAG, 'avVersion() -> %{public}s', this.ffmpeg);
        })
      Text('av_version_info: ' + this.ffmpeg)
        .fontSize(14)

      Button('depsReport()')
        .onClick(() => {
          const d: DepsReport = depsReport();
          this.deps = `ffmpeg=${d.ffmpeg} mbedtls=${d.mbedtls} zlib=${d.zlib} sonic=${d.sonic}`;
          hilog.info(DOMAIN, TAG, 'depsReport() -> %{public}s', this.deps);
        })
      Text(this.deps)
        .fontSize(14)

      Divider().margin({ top: 8, bottom: 8 })

      TextInput({ text: this.server, placeholder: 'server host[:port]' })
        .onChange((v: string) => { this.server = v; })
      TextInput({ text: this.share, placeholder: 'share' })
        .onChange((v: string) => { this.share = v; })
      TextInput({ text: this.remotePath, placeholder: 'path inside the share' })
        .onChange((v: string) => { this.remotePath = v; })
      Row({ space: 8 }) {
        TextInput({ text: this.user, placeholder: 'user' })
          .layoutWeight(1)
          .onChange((v: string) => { this.user = v; })
        TextInput({ text: this.password, placeholder: 'password' })
          .layoutWeight(1)
          .onChange((v: string) => { this.password = v; })
      }

      Button('smbProbe() — the D3 bridge')
        .onClick(() => {
          try {
            const r: SmbProbeResult = smbProbe(this.server, this.share, this.remotePath,
              this.user, this.password);
            this.probeOut = `size=${r.size} head=${r.head}`;
            hilog.info(DOMAIN, TAG, 'smbProbe() -> %{public}s', this.probeOut);
          } catch (e) {
            this.probeOut = 'FAILED: ' + (e as Error).message;
            hilog.error(DOMAIN, TAG, 'smbProbe() -> %{public}s', this.probeOut);
          }
        })
      Text(this.probeOut)
        .fontSize(14)

      Divider().margin({ top: 8, bottom: 8 })

      /* Task 5.3: the protocol one-click regression (the spec's 全清单在 demo 一键回归).  The
       * fields are editable on purpose — the tester's sources; the password above is the
       * tester's to fill.  The automated mirror is ProtocolRegression.test.ets. */
      TextInput({ text: this.regHttps, placeholder: 'https source' })
        .onChange((v: string) => { this.regHttps = v; })
      TextInput({ text: this.regRtmp, placeholder: 'rtmp source (needs a live server)' })
        .onChange((v: string) => { this.regRtmp = v; })
      TextInput({ text: this.regRtsp, placeholder: 'rtsp source (needs a live server)' })
        .onChange((v: string) => { this.regRtsp = v; })
      Button('protocol regression (one-click)')
        .onClick(() => { this.protocolRegression(); })
      Text(this.regOut)
        .fontSize(14)

      Button('audioSpike() - can this device produce sound?')
        .onClick(() => {
          try {
            const r: AudioSpikeResult = audioSpike();
            this.audioOut = `gen=${r.generate_renderer} start=${r.start} cb=${r.callbacks_seen} ` +
              `under=${r.underflow_count} | ${r.note}`;
            hilog.info(DOMAIN, TAG, 'audioSpike() -> %{public}s', this.audioOut);
          } catch (e) {
            this.audioOut = 'FAILED: ' + (e as Error).message;
            hilog.error(DOMAIN, TAG, 'audioSpike() -> %{public}s', this.audioOut);
          }
        })
      Text(this.audioOut)
        .fontSize(14)

      Divider().margin({ top: 8, bottom: 8 })

      /* Task 2.4: the XComponent surface, registered on load; the buttons drive the pipeline.
       * The picture IS the test — screenshot per mode, compared against the reference tool's
       * own extracted frames (BT.601 limited is the matrix the goldens' encoder produced). */
      /* Task 3.1: the panel rides the surface in a Stack — the spec's panel over the picture,
       * tap to toggle, 3 s no-op to hide (the scenario the ohosTest drives against the model). */
      Stack() {
        XComponent({ id: 'cyplayer_surface', type: XComponentType.SURFACE, controller: this.xcController })
          .onLoad(() => {
            try {
              const rect = this.xcController.getXComponentSurfaceRect();
              registerXComponent(this.xcController.getXComponentSurfaceId(),
                rect.surfaceWidth, rect.surfaceHeight);
              this.playOut = 'surface registered';
              hilog.info(DOMAIN, TAG, 'registerXComponent ok');
            } catch (e) {
              this.playOut = 'register FAILED: ' + (e as Error).message;
              hilog.error(DOMAIN, TAG, 'registerXComponent -> %{public}s', this.playOut);
            }
          })
          .width('100%')
          .height('100%')

        ControlPanel({ model: this.panelModel, title: 'golden.mp4',
          state: this.panelState, callbacks: this.panelCallbacks,
          style: this.panelStyle, gestureModel: this.demoGestures, isFullscreen: true })

        LoadingIndicator({ model: this.loadingModel, style: this.panelStyle })

        SubtitleView({ model: this.subModel })   /* task 3.6 — the 字幕轨 display end */
      }
      .width('100%')
      .height(200)

      /* The RGB fallback display — appears when a frame's format cannot take the YUV path. */
      if (this.showFallback) {
        Image(this.fallbackPix)
          .width('100%')
          .height(200)
      }

      TextInput({ text: this.playPath, placeholder: 'empty = shipped golden.mp4; or a path the app can open' })
        .onChange((v: string) => { this.playPath = v; })
      Row({ space: 8 }) {
        Button('Play')
          .onClick(() => {
            try {
              playVideo(this.ensureSample(), this.playStream, this.playMode);
              this.playOut = `playing stream ${this.playStream} mode ${this.playMode}`;
              this.startSyncSampler();
              hilog.info(DOMAIN, TAG, 'playVideo -> %{public}s', this.playOut);
            } catch (e) {
              this.playOut = 'FAILED: ' + (e as Error).message;
              hilog.error(DOMAIN, TAG, 'playVideo -> %{public}s', this.playOut);
            }
          })
        Button('Stop')
          .onClick(() => {
            try {
              stopVideo();
              this.stopSyncSampler();
              this.playOut = 'stopped';
              hilog.info(DOMAIN, TAG, 'stopVideo ok');
            } catch (e) {
              this.playOut = 'FAILED: ' + (e as Error).message;
              hilog.error(DOMAIN, TAG, 'stopVideo -> %{public}s', this.playOut);
            }
          })
      }
      Row({ space: 8 }) {
        Button('Letterbox')
          .onClick(() => { this.playMode = RENDER_MODE_LETTERBOX; setMode(this.playMode); })
        Button('CropFill')
          .onClick(() => { this.playMode = RENDER_MODE_CROPFILL; setMode(this.playMode); })
        Button('Stretch')
          .onClick(() => { this.playMode = RENDER_MODE_STRETCH; setMode(this.playMode); })
      }
      /* Task 2.6's speed buttons — the full speed UI is 3.x's; these exist so the 2x
       * verification run is a button tap, not a typing session (the IME gets killed here). */
      Row({ space: 8 }) {
        Button('1x')
          .onClick(() => { setSpeed(1.0); this.playOut = 'speed 1x'; })
        Button('2x')
          .onClick(() => { setSpeed(2.0); this.playOut = 'speed 2x'; })
      }
      Text(this.playOut)
        .fontSize(14)
    }
    .width('100%')
    .padding(16)
    .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
  }
}
