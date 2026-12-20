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
import { router } from '@kit.ArkUI';
/* 4.5 (D-ux7): the engine side-effect import (the KernelFFmpeg page's mechanism, D4) — the
 * registry's optionality default then resolves this page's PlayerView to kernel B, the kernel
 * that HAS the mode knob (kernel A stores renderMode, AVPlayer exposes no such knob, so the
 * 画面比例 entry could not change the picture's shape there).  The proof needs the knob. */
import '@cy/harmonyos-ffmpeg';
import { avVersion, depsReport, smbProbe, DepsReport, SmbProbeResult,
  playVideo, playbackStatus, setMode, stopVideo, setSpeed, clocks, ClocksResult,
  RENDER_MODE_LETTERBOX, RENDER_MODE_CROPFILL, RENDER_MODE_STRETCH,
  BreakpointTracker, BreakpointTier, LayoutPanel, attachBreakpoint,
  PlayerView, PlayerViewController } from '@cy/harmonyos-player';

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

@Entry
@Component
struct Index {
  /* The scaffold constant left the public entry (openspec change sdk-consumer, D19).  The demo
   * is a consumer now, and a consumer's proof that the HAR imported is that its API resolves —
   * the type of the imports above is the check, this flag is only the line the page prints. */
  @State scaffold: boolean = true;
  @State ffmpeg: string = '(not probed)';
  @State deps: string = '(not probed)';
  @State probeOut: string = '(not probed)';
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

  /* Task 4.1: the picture is the COMPONENT's now.  The page keeps the probes; PlayerView owns
   * the surface, the panel, the gestures, the loading ring, the subtitles and the fallback
   * display.  The controller is how a host writes into a component it did not build. */
  private viewCtrl: PlayerViewController = new PlayerViewController();
  @State viewSrc: string = '';
  /* Empty = the shipped sample (golden.mp4, copied into the sandbox on first Play).  The app's
   * own view of its sandbox is /data/storage/el2/base/... — the /data/app/el2/100/base/<bundle>
   * spelling is the host's mount of the same directory and does NOT open from inside the app
   * (measured: ENOENT), so the sample path is built from filesDir, never typed. */
  @State playPath: string = '';
  @State playStream: number = 0;   /* golden.mp4's video stream — see tests/golden/expected.json */
  @State playMode: number = RENDER_MODE_LETTERBOX;
  @State playOut: string = '(not started)';

  /* Task 2.6's sync sampler: every 15 s during playback, log both clocks and their diff.
   * The 10-minute 2x run parses these SYNC lines from hilog and asserts |diff| < 100 ms
   * throughout — the spec's number, measured automatically. */
  /* Task 3.4's live breakpoint readout — the four form factors the spec's 响应式布局 bar names
   * cannot all be this emulator (it is a phone, so it shows sm), but on a fold-open, a tablet
   * or a 2in1 this line moves the moment the window does, and the panels reflow with it. */
  private bpTracker: BreakpointTracker = new BreakpointTracker();
  @State bpLine: string = 'bp: (not attached)';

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
    /* The V-flip belongs to the COMPONENT now (PlayerView sets it in its own aboutToAppear —
     * the same measured fact, stated once, for every consumer). */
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
    /* The sample is staged here, so the component has something to open on its first load. */
    this.viewSrc = this.ensureSample();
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

      /* Task 5.4: the two kernel demo pages — FFmpeg (B, engine self-registers on import) vs
       * system (A, pinned via kernel:'system').  Both autoplay the staged sample. */
      Button('kernel demo — FFmpeg (B)')
        .onClick(() => { router.pushUrl({ url: 'pages/KernelFFmpeg' }); })
      Button('kernel demo — system (A)')
        .onClick(() => { router.pushUrl({ url: 'pages/KernelSystem' }); })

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


      Divider().margin({ top: 8, bottom: 8 })

      /* Task 2.4: the XComponent surface, registered on load; the buttons drive the pipeline.
       * The picture IS the test — screenshot per mode, compared against the reference tool's
       * own extracted frames (BT.601 limited is the matrix the goldens' encoder produced). */
      /* Task 3.1: the panel rides the surface in a Stack — the spec's panel over the picture,
       * tap to toggle, 3 s no-op to hide (the scenario the ohosTest drives against the model). */
      /* Task 4.1: the whole assembly is the COMPONENT.  defaultInstance: this page's raw
       * probes (the protocol regression's playVideo/stopVideo) drive handle 0, and so does the
       * view — one owner, no second surface.  A page that could show more than one player
       * leaves the flag false and gets registry instances. */
      PlayerView({ src: this.viewSrc, streamIndex: this.playStream,
        title: 'golden.mp4', autoplay: false, showControls: true,
        defaultInstance: true, controller: this.viewCtrl,
        /* 4.3: the host-supplied menu — the spec's 更多设置面板（数据驱动）shape: the page
         * builds the entries, the view owns the model.  4.5 adds the 画面比例 entry here. */
        menuEntries: [
          { title: '回到开头', icon: '⏮', action: () => { this.viewCtrl.seekTo(0); } },
          { title: '倍速', icon: '▶', subTitle: '播放倍速', subItems: [
            { title: '0.5×', icon: '', action: () => { setSpeed(0.5); } },
            { title: '1×', icon: '', action: () => { setSpeed(1.0); } },
            { title: '2×', icon: '', action: () => { setSpeed(2.0); } },
          ] },
          /* 4.5 (D-ux7): the aspect entry — the demo's proof of the per-instance mode path.
           * The action rides the SETTINGS channel (viewCtrl.setRenderMode -> the core's
           * setSetting -> 4.4's gate routes it by handle: a registry instance gets its own
           * setModeH, the owner the legacy setMode), and keeps the page's playMode in step so
           * the mode buttons below and the protocol regression share one truth. */
          { title: '画面比例', icon: '▣', subTitle: '画面比例', subItems: [
            { title: '自适应', icon: '', action: () => { this.playMode = RENDER_MODE_LETTERBOX; this.viewCtrl.setRenderMode(RENDER_MODE_LETTERBOX); } },
            { title: '填充', icon: '', action: () => { this.playMode = RENDER_MODE_CROPFILL; this.viewCtrl.setRenderMode(RENDER_MODE_CROPFILL); } },
            { title: '拉伸', icon: '', action: () => { this.playMode = RENDER_MODE_STRETCH; this.viewCtrl.setRenderMode(RENDER_MODE_STRETCH); } },
          ] },
          /* 6.1: the 选集 grid — D-design6's grid layout (a wrapping episode grid).  Reached via
           * the 选集 quick entry's openMenu (below); the sub-items are the episodes. */
          { title: '选集', icon: '▦', subTitle: '选集', layout: 'grid', subItems: [
            { title: '第 1 集', icon: '', action: () => { this.viewCtrl.seekTo(0); this.playOut = '选集：第 1 集'; } },
            { title: '第 2 集', icon: '', action: () => { this.playOut = '选集：第 2 集'; } },
            { title: '第 3 集', icon: '', action: () => { this.playOut = '选集：第 3 集'; } },
            { title: '第 4 集', icon: '', action: () => { this.playOut = '选集：第 4 集'; } },
          ] },
        ],
        /* 6.1 (D-design3): the design's quick entries as bottom-row chips — the host's actions.
         * 倍速/选集 open the sheet AT their tab (openMenu -> MenuModel.openAt); 字幕 is a simple
         * proof that a chip fires; 下一集 skips forward.  Indices match the menuEntries order
         * above (回到开头 0 / 倍速 1 / 画面比例 2 / 选集 3). */
        quickEntries: [
          { label: '倍速', action: () => { this.viewCtrl.openMenu(1); } },
          { label: '字幕', action: () => { this.playOut = '字幕：在 ⋯ 菜单选择'; hilog.info(DOMAIN, TAG, 'quick: 字幕'); } },
          { label: '选集', action: () => { this.viewCtrl.openMenu(3); } },
          { label: '下一集', action: () => { this.viewCtrl.seekTo(playbackStatus().position_us + 60_000_000); this.playOut = '下一集（+60 s）'; } },
        ],
        callbacks: {
          onBack: () => { hilog.info(DOMAIN, TAG, 'panel: back'); },
          onFullscreen: () => { hilog.info(DOMAIN, TAG, 'panel: fullscreen'); },
          /* 6.1 (D-design4): the cast entry's hook — the HAR adds the button, the host the
           * mechanism.  The demo's "mechanism" is a proof line (a real cast rides the host's own
           * session; the HAR ships button + hook only). */
          onCast: () => { this.playOut = 'cast：投屏（demo 钩子）'; hilog.info(DOMAIN, TAG, 'panel: cast'); },
          onEvent: (type: string, code: number, message: string) => {
            if (type === 'error')
              this.playOut = 'error: ' + message;
          },
        } })
        .width('100%')
        .height(200)

      TextInput({ text: this.playPath, placeholder: 'empty = shipped golden.mp4; or a path the app can open' })
        .onChange((v: string) => { this.playPath = v; })
      Row({ space: 8 }) {
        Button('Play')
          .onClick(() => {
            /* The component's own verbs (PlayerViewController) — the page no longer reaches
             * through it into the native bridge. */
            this.viewSrc = this.ensureSample();
            this.viewCtrl.play();
            this.playOut = `playing stream ${this.playStream} mode ${this.playMode}`;
            this.startSyncSampler();
            hilog.info(DOMAIN, TAG, 'PlayerView.play -> %{public}s', this.playOut);
          })
        Button('Stop')
          .onClick(() => {
            this.viewCtrl.stop();
            this.stopSyncSampler();
            this.playOut = 'stopped';
            hilog.info(DOMAIN, TAG, 'PlayerView.stop ok');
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
