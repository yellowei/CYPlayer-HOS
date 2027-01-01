/*
 * Demo page — task 1.3's blank page plus task 1.2's two probes.
 *
 * The probe fields are editable rather than hardcoded on purpose: the device half of 1.2
 * is "the log shows both outputs", and that needs a real share on the tester's network.
 * Recompiling to change a server name is not a verification harness.
 *
 * Visual layer: dark glass theme mirroring the player's own design tokens (DemoTheme.ets) —
 * labelled cards for the page entries, the embedded PlayerView, the engine probes, the SMB
 * bridge and the protocol regression; accent #3ddc97 everywhere the player uses it.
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
import { D_ACCENT, D_ACCENT_SOFT, D_ON_ACCENT, D_TXT, D_SUB, D_MUTED, D_PANEL, D_PANEL_HI,
  D_LINE, D_INPUT, D_WELL, D_BG } from '../common/DemoTheme';
import { setFullscreenOrientation } from '../common/Fullscreen';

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
  /* Defaults now point at the LOCAL protocol bed (tests/beds/start-bed.ps1 up): the docker
   * containers cyplayer-bed-ftp / -sftp / -smb serve tests/beds/media on 2121 / 2222 / 4445 with
   * account cyp / cyp-pass.  The emulator reaches the host as 10.0.2.2; a real device needs the
   * host's WLAN IP in these fields (and the bed started with -PasvAddress <that IP>).  The
   * fields stay editable — a tester's own share is theirs to fill; nothing here is a secret
   * (the bed's account is documented in tests/beds/README.md and committed there on purpose).
   *
   * smbp:// carries host:port (avio_smbp.h keeps host[:port]); the bed uses 4445 because
   * Windows' own SMB service owns 445.  The served media dir holds only the fixtures the
   * protocol cases use (golden.mp4 — see tests/beds/README.md); the 2026-11 Mac bed at
   * 192.168.50.20 and its share "share"/user mickey are gone. */
  @State server: string = '10.0.2.2:4445';
  @State share: string = 'share';
  @State remotePath: string = 'golden.mp4';
  @State user: string = 'cyp';
  @State password: string = 'cyp-pass';
  /* Task 5.3: the protocol one-click regression's editable cases (the 1.2 rule: the tester's
   * sources, not panel constants).  rtmp/rtsp point at a closed port on the bed host — a
   * connection-refused answer is the connection-class proof that the protocols are compiled in
   * (an uncompiled one answers "Protocol not found"). */
  @State regHttps: string = 'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/ForBiggerBlazes.mp4';
  @State regRtmp: string = 'rtmp://10.0.2.2/live/test';
  @State regRtsp: string = 'rtsp://10.0.2.2/live/test';
  @State regFtp: string = 'ftp://cyp:cyp-pass@10.0.2.2:2121/golden.mp4';
  @State regSftp: string = 'sftp://cyp:cyp-pass@10.0.2.2:2222/golden.mp4';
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
  /* Immersive window (EntryAbility): the system-bar avoid heights in px, published to AppStorage. */
  @StorageProp('demoSafeTopPx') safeTopPx: number = 0;
  @StorageProp('demoSafeBottomPx') safeBottomPx: number = 0;
  /* Fullscreen (2026-12-22): the host owns the transition now — every other section leaves the
   * screen, the player card fills the window and the window turns to landscape.  rootH is the
   * root Stack's height in vp (onAreaChange — follows the rotation without a window-resize
   * listener, whose single callback slot belongs to BreakpointTracker). */
  @State isFs: boolean = false;
  @State rootH: number = 0;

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

  /* Fullscreen toggle (2026-12-22): the panel's fullscreen button forwards here (PlayerView's
   * callbacks.onFullscreen).  isFs drives the layout; the orientation request follows through
   * the shared helper (landscape IS fullscreen, D11). */
  private toggleFullscreen(): void {
    this.isFs = !this.isFs;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    setFullscreenOrientation(ctx, this.isFs);
    hilog.info(DOMAIN, TAG, 'panel: fullscreen -> %{public}s', this.isFs.toString());
  }

  /* System back (2026-12-22): fullscreen exits first; otherwise the page's own default applies
   * (Index is the root — false lets the system handle it). */
  onBackPress(): boolean {
    if (this.isFs) {
      this.toggleFullscreen();
      return true;
    }
    return false;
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
   * ProtocolRegression.test.ets; the ftp / sftp / smbp legs default to the local docker bed
   * (tests/beds/start-bed.ps1 up), reachable from the emulator as 10.0.2.2. */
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
    /* The page's own PlayerView owns the DEFAULT handle (defaultInstance: true) and has the
     * staged sample open (Prepared) from page start — the legacy playVideo() below would be
     * refused with "playback already running (the DEFAULT instance is single)".  Stop the view
     * first: close() → stop → reset → Idle frees native's default slot for the legacy verbs. */
    this.viewCtrl.stop();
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
    await this.regLeg('ftp', this.regFtp);
    await this.regLeg('sftp', this.regSftp);
    const cred = this.user ? this.user + (this.password ? ':' + this.password : '') + '@' : '';
    await this.regLeg('smbp', 'smbp://' + cred + this.server + '/' + this.share + '/' + this.remotePath);
    await this.regLeg('smb-old(expect the smbp hint)', 'smb://' + this.server + '/' + this.share + '/' + this.remotePath);
    this.regOut = 'regression done — see the log';
    hilog.info(DOMAIN, TAG, '5.3 demo: one-click regression complete');
  }

  /* ── shared demo-UI pieces (dark theme, see DemoTheme.ets) ── */

  @Builder
  SectionTitle(title: string, hint: string) {
    Row({ space: 8 }) {
      Column().width(4).height(15).borderRadius(2).backgroundColor(D_ACCENT)
      Text(title).fontSize(15).fontWeight(FontWeight.Medium).fontColor(D_TXT)
      Blank()
      Text(hint).fontSize(11).fontColor(D_MUTED)
    }
    .width('100%')
  }

  @Builder
  NavRow(icon: Resource, title: string, desc: string, url: string) {
    Row({ space: 12 }) {
      Column() {
        Image(icon).width(20).height(20).fillColor(D_ACCENT)
      }
      .width(38).height(38).borderRadius(12).backgroundColor(D_ACCENT_SOFT)
      .justifyContent(FlexAlign.Center)

      Column({ space: 2 }) {
        Text(title).fontSize(15).fontWeight(FontWeight.Medium).fontColor(D_TXT)
        Text(desc).fontSize(12).fontColor(D_MUTED)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Image($r('app.media.ic_cy_back')).width(14).height(14).fillColor(D_MUTED).rotate({ angle: 180 })
    }
    .width('100%')
    .padding(10)
    .borderRadius(14)
    .backgroundColor(D_PANEL_HI)
    .onClick(() => { router.pushUrl({ url: url }); })
  }

  /* These builders read this.playMode directly (not a by-value param): a @Builder param passed
   * by value does not re-render when @State changes, which would leave the selected chip stale. */
  @Builder
  ModeChips() {
    Row({ space: 8 }) {
      Text('画面').fontSize(12).fontColor(D_MUTED).width(32)
      Text('自适应')
        .fontSize(13)
        .fontColor(this.playMode === RENDER_MODE_LETTERBOX ? D_ACCENT : D_SUB)
        .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        .borderRadius(999)
        .backgroundColor(this.playMode === RENDER_MODE_LETTERBOX ? D_ACCENT_SOFT : '#14FFFFFF')
        .border({ width: 1, color: this.playMode === RENDER_MODE_LETTERBOX ? D_ACCENT : D_LINE })
        .onClick(() => { this.playMode = RENDER_MODE_LETTERBOX; setMode(this.playMode); })
      Text('填充')
        .fontSize(13)
        .fontColor(this.playMode === RENDER_MODE_CROPFILL ? D_ACCENT : D_SUB)
        .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        .borderRadius(999)
        .backgroundColor(this.playMode === RENDER_MODE_CROPFILL ? D_ACCENT_SOFT : '#14FFFFFF')
        .border({ width: 1, color: this.playMode === RENDER_MODE_CROPFILL ? D_ACCENT : D_LINE })
        .onClick(() => { this.playMode = RENDER_MODE_CROPFILL; setMode(this.playMode); })
      Text('拉伸')
        .fontSize(13)
        .fontColor(this.playMode === RENDER_MODE_STRETCH ? D_ACCENT : D_SUB)
        .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        .borderRadius(999)
        .backgroundColor(this.playMode === RENDER_MODE_STRETCH ? D_ACCENT_SOFT : '#14FFFFFF')
        .border({ width: 1, color: this.playMode === RENDER_MODE_STRETCH ? D_ACCENT : D_LINE })
        .onClick(() => { this.playMode = RENDER_MODE_STRETCH; setMode(this.playMode); })
    }
    .width('100%')
  }

  @Builder
  ActionBtn(label: string, act: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor(D_ACCENT)
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .borderRadius(999)
      .backgroundColor(D_ACCENT_SOFT)
      .border({ width: 1, color: '#593ddc97' })
      .onClick(act)
  }

  @Builder
  PillButton(label: string, primary: boolean, act: () => void) {
    Text(label)
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .fontColor(primary ? D_ON_ACCENT : D_TXT)
      .padding({ left: 26, right: 26, top: 9, bottom: 9 })
      .borderRadius(999)
      .backgroundColor(primary ? D_ACCENT : D_PANEL_HI)
      .border({ width: 1, color: primary ? D_ACCENT : D_LINE })
      .onClick(act)
  }

  @Builder
  Field(text: string, hint: string, onEdit: (v: string) => void) {
    TextInput({ text: text, placeholder: hint })
      .onChange(onEdit)
      .height(42)
      .fontSize(13)
      .fontColor(D_TXT)
      .placeholderColor(D_MUTED)
      .placeholderFont({ size: 13 })
      .backgroundColor(D_INPUT)
      .borderRadius(10)
      .border({ width: 1, color: D_LINE })
      .caretColor(D_ACCENT)
  }

  /* Result wells — each reads its @State directly so the text refreshes when a probe returns. */
  @Builder
  PlayOutWell() {
    Text(this.playOut)
      .fontSize(12).fontColor(D_SUB).width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10).backgroundColor(D_WELL)
  }

  @Builder
  FfmpegWell() {
    Text('av_version_info: ' + this.ffmpeg)
      .fontSize(12).fontColor(D_SUB).width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10).backgroundColor(D_WELL)
  }

  @Builder
  DepsWell() {
    Text(this.deps)
      .fontSize(12).fontColor(D_SUB).width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10).backgroundColor(D_WELL)
  }

  @Builder
  ProbeWell() {
    Text(this.probeOut)
      .fontSize(12).fontColor(D_SUB).width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10).backgroundColor(D_WELL)
  }

  @Builder
  RegWell() {
    Text(this.regOut)
      .fontSize(12).fontColor(D_SUB).width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10).backgroundColor(D_WELL)
  }

  build() {
    Stack() {
      /* Background layer only — expanded under the system bars (immersive); the content
       * below stays inside the safe area. */
      Column()
        .width('100%').height('100%')
        .linearGradient({ angle: 180, colors: D_BG })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Scroll() {
      Column({ space: 14 }) {
        /* 2026-12-22 (fullscreen): the header and the entry cards leave the screen while
         * fullscreen; the player card below is the only thing left and fills the window. */
        if (!this.isFs) {
        /* ── Header: brand mark + HAR status pill ── */
        Row() {
          Column({ space: 4 }) {
            Row({ space: 10 }) {
              Column() {
                Image($r('app.media.ic_cy_play')).width(16).height(16).fillColor(D_ON_ACCENT)
              }
              .width(34).height(34).borderRadius(11).backgroundColor(D_ACCENT)
              .justifyContent(FlexAlign.Center)

              Text('CYPlayer').fontSize(28).fontWeight(FontWeight.Bold).fontColor(D_TXT)
            }
            Text('HarmonyOS 播放器组件 · Demo').fontSize(13).fontColor(D_MUTED)
          }
          .alignItems(HorizontalAlign.Start)

          Blank()

          Row({ space: 6 }) {
            Column().width(6).height(6).borderRadius(3)
              .backgroundColor(this.scaffold ? D_ACCENT : '#FF5252')
            Text(this.scaffold ? 'HAR OK' : 'HAR FAIL')
              .fontSize(11)
              .fontColor(this.scaffold ? D_ACCENT : '#FF5252')
          }
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(999)
          .backgroundColor(D_ACCENT_SOFT)
        }
        .width('100%')

        Text(this.bpLine).fontSize(11).fontColor(D_MUTED)

        /* ── 演示页面入口 ── */
        Column({ space: 8 }) {
          this.SectionTitle('演示页面', '5 个入口')
          this.NavRow($r('app.media.ic_cy_sun'), '4K 专项测试', '4K60 HEVC 阶梯 · 真实 4K60 测试台 · 一键巡检', 'pages/Play4K')
          this.NavRow($r('app.media.ic_cy_play'), '列表场景', '滑动自动播放 · 离开自动停止', 'pages/ListDemo')
          this.NavRow($r('app.media.ic_cy_fastforward'), '内核演示 · FFmpeg', 'Kernel B · 引擎自注册，默认解析', 'pages/KernelFFmpeg')
          this.NavRow($r('app.media.ic_cy_rewind'), '内核演示 · 系统', 'Kernel A · AVPlayer，显式钉住', 'pages/KernelSystem')
          this.NavRow($r('app.media.ic_cy_preview'), '图标墙', '18 枚内置矢量图标 · 染色验证', 'pages/IconWall')
        }
        .width('100%')
        .padding(14)
        .borderRadius(18)
        .backgroundColor(D_PANEL)
        .border({ width: 1, color: D_LINE })
        }

        /* ── PlayerView 卡片 ── */
        Column({ space: 10 }) {
          if (!this.isFs) {
            this.SectionTitle('播放器 PlayerView', '手势 · 面板 · 菜单弹层')
          }

          /* Task 2.4/3.1/4.1: the whole assembly is the COMPONENT — surface, panel, gestures,
           * menus.  defaultInstance: this page's raw probes (the protocol regression's
           * playVideo/stopVideo) drive handle 0, and so does the view — one owner, no second
           * surface.  A page that could show more than one player leaves the flag false and gets
           * registry instances.  The rounded card clips the picture to the theme's corners. */
          Column() {
            PlayerView({ src: this.viewSrc, streamIndex: this.playStream,
              title: 'golden.mp4', subtitle: '第 1 集 · 1080P · demo', autoplay: false, showControls: true,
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
                /* 6.1: the 选集 grid — D-design6's grid layout (a wrapping episode grid).  Reached
                 * via the 选集 quick entry's openMenu (below); the sub-items are the episodes. */
                { title: '选集', icon: '▦', subTitle: '选集', layout: 'grid', subItems: [
                  { title: '第 1 集', icon: '', action: () => { this.viewCtrl.seekTo(0); this.playOut = '选集：第 1 集'; } },
                  { title: '第 2 集', icon: '', action: () => { this.playOut = '选集：第 2 集'; } },
                  { title: '第 3 集', icon: '', action: () => { this.playOut = '选集：第 3 集'; } },
                  { title: '第 4 集', icon: '', action: () => { this.playOut = '选集：第 4 集'; } },
                ] },
              ],
              /* 6.1 (D-design3): the design's quick entries as bottom-row chips — the host's
               * actions.  倍速/选集 open the sheet AT their tab (openMenu -> MenuModel.openAt);
               * 字幕 is a simple proof that a chip fires.  Indices match the menuEntries order
               * above (回到开头 0 / 倍速 1 / 画面比例 2 / 选集 3).  Decode is the SDK's built-in
               * chip now (ControlPanel) — the host writes no decode UI. */
              quickEntries: [
                { label: '倍速', action: () => { this.viewCtrl.openMenu(1); } },
                { label: '字幕', action: () => { this.playOut = '字幕：在 ⋯ 菜单选择'; hilog.info(DOMAIN, TAG, 'quick: 字幕'); } },
                { label: '选集', action: () => { this.viewCtrl.openMenu(3); } },
              ],
              callbacks: {
                /* 2026-12-22: the panel's top-left back — fullscreen exits first; on the page
                 * itself (not fullscreen) Index is the root, so there is nothing to go back to. */
                onBack: () => {
                  if (this.isFs) {
                    this.toggleFullscreen();
                  } else {
                    hilog.info(DOMAIN, TAG, 'panel: back');
                  }
                },
                onFullscreen: () => { this.toggleFullscreen(); },
                /* 6.1 (D-design4): the cast entry's hook — the HAR adds the button, the host the
                 * mechanism.  The demo's "mechanism" is a proof line (a real cast rides the host's
                 * own session; the HAR ships button + hook only). */
                onCast: () => { this.playOut = 'cast：投屏（demo 钩子）'; hilog.info(DOMAIN, TAG, 'panel: cast'); },
                /* player-ui-polish 2.5: the next-episode hook — providing it makes the panel's
                 * next button appear (the old 下一集 quick chip moved here). */
                onNext: () => {
                  this.viewCtrl.seekTo(this.viewCtrl.status().position_us + 60_000_000);
                  this.playOut = '下一集（+60 s）';
                },
                onEvent: (type: string, code: number, message: string) => {
                  if (type === 'error')
                    this.playOut = 'error: ' + message;
                },
              } })
              .width('100%')
              .height('100%')
          }
          .width('100%')
          .height(this.isFs ? (this.rootH > 0 ? this.rootH : 280) : 280)
          .borderRadius(this.isFs ? 0 : 16)
          .clip(true)
          .border({ width: this.isFs ? 0 : 1, color: D_LINE })

          /* 2026-12-22 (fullscreen): only the player stays; the page's own controls return on exit. */
          if (!this.isFs) {
          Row({ space: 10 }) {
            this.PillButton('播放', true, () => {
              /* The component's own verbs (PlayerViewController) — the page no longer reaches
               * through it into the native bridge. */
              this.viewSrc = this.ensureSample();
              this.viewCtrl.play();
              this.playOut = `playing stream ${this.playStream} mode ${this.playMode}`;
              this.startSyncSampler();
              hilog.info(DOMAIN, TAG, 'PlayerView.play -> %{public}s', this.playOut);
            })
            this.PillButton('停止', false, () => {
              this.viewCtrl.stop();
              this.stopSyncSampler();
              this.playOut = 'stopped';
              hilog.info(DOMAIN, TAG, 'PlayerView.stop ok');
            })
          }
          .width('100%')

          this.ModeChips()

          Row({ space: 8 }) {
            Text('倍速').fontSize(12).fontColor(D_MUTED).width(32)
            /* Task 2.6's speed buttons — the full speed UI is 3.x's; these exist so the 2x
             * verification run is a button tap, not a typing session (the IME gets killed here). */
            Text('1×')
              .fontSize(13).fontColor(D_SUB)
              .padding({ left: 14, right: 14, top: 6, bottom: 6 })
              .borderRadius(999).backgroundColor('#14FFFFFF').border({ width: 1, color: D_LINE })
              .onClick(() => { setSpeed(1.0); this.playOut = 'speed 1x'; })
            Text('2×')
              .fontSize(13).fontColor(D_SUB)
              .padding({ left: 14, right: 14, top: 6, bottom: 6 })
              .borderRadius(999).backgroundColor('#14FFFFFF').border({ width: 1, color: D_LINE })
              .onClick(() => { setSpeed(2.0); this.playOut = 'speed 2x'; })
          }
          .width('100%')

          this.Field(this.playPath, 'empty = shipped golden.mp4; or a path the app can open',
            (v: string) => { this.playPath = v; })
          this.PlayOutWell()
          }
        }
        .width('100%')
        .padding({
          left: this.isFs ? 0 : 14, right: this.isFs ? 0 : 14,
          top: this.isFs ? 0 : 14, bottom: this.isFs ? 0 : 14,
        })
        .borderRadius(this.isFs ? 0 : 18)
        .backgroundColor(this.isFs ? '#000000' : D_PANEL)
        .border({ width: this.isFs ? 0 : 1, color: D_LINE })

        /* 2026-12-22 (fullscreen): the probe cards stay below on the normal page only. */
        if (!this.isFs) {
        /* ── 引擎探针 ── */
        Column({ space: 10 }) {
          this.SectionTitle('引擎探针', 'cyffmpeg')
          Row({ space: 8 }) {
            this.ActionBtn('avVersion()', () => {
              this.ffmpeg = avVersion();
              hilog.info(DOMAIN, TAG, 'avVersion() -> %{public}s', this.ffmpeg);
            })
            this.ActionBtn('depsReport()', () => {
              const d: DepsReport = depsReport();
              this.deps = `ffmpeg=${d.ffmpeg} mbedtls=${d.mbedtls} zlib=${d.zlib} sonic=${d.sonic}`;
              hilog.info(DOMAIN, TAG, 'depsReport() -> %{public}s', this.deps);
            })
          }
          .width('100%')
          this.FfmpegWell()
          this.DepsWell()
        }
        .width('100%')
        .padding(14)
        .borderRadius(18)
        .backgroundColor(D_PANEL)
        .border({ width: 1, color: D_LINE })

        /* ── SMB 探测 ── */
        Column({ space: 10 }) {
          this.SectionTitle('SMB 探测', 'AVIO bridge')
          this.Field(this.server, 'server host[:port]', (v: string) => { this.server = v; })
          this.Field(this.share, 'share', (v: string) => { this.share = v; })
          this.Field(this.remotePath, 'path inside the share', (v: string) => { this.remotePath = v; })
          Row({ space: 8 }) {
            Column() {
              this.Field(this.user, 'user', (v: string) => { this.user = v; })
            }.layoutWeight(1)
            Column() {
              this.Field(this.password, 'password', (v: string) => { this.password = v; })
            }.layoutWeight(1)
          }
          .width('100%')
          Row() {
            this.ActionBtn('smbProbe() — the D3 bridge', () => {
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
          }
          .width('100%')
          this.ProbeWell()
        }
        .width('100%')
        .padding(14)
        .borderRadius(18)
        .backgroundColor(D_PANEL)
        .border({ width: 1, color: D_LINE })

        /* ── 协议回归 ── */
        Column({ space: 10 }) {
          this.SectionTitle('协议回归', '一键全清单')
          /* Task 5.3: the protocol one-click regression (the spec's 全清单在 demo 一键回归).  The
           * fields are editable on purpose — the tester's sources; the password above is the
           * tester's to fill.  The automated mirror is ProtocolRegression.test.ets. */
          this.Field(this.regHttps, 'https source', (v: string) => { this.regHttps = v; })
          this.Field(this.regRtmp, 'rtmp source (needs a live server)', (v: string) => { this.regRtmp = v; })
          this.Field(this.regRtsp, 'rtsp source (needs a live server)', (v: string) => { this.regRtsp = v; })
          this.Field(this.regFtp, 'ftp source (local bed: port 2121)', (v: string) => { this.regFtp = v; })
          this.Field(this.regSftp, 'sftp source (local bed: port 2222)', (v: string) => { this.regSftp = v; })
          Row() {
            this.ActionBtn('protocol regression (one-click)', () => { this.protocolRegression(); })
          }
          .width('100%')
          this.RegWell()
        }
        .width('100%')
        .padding(14)
        .borderRadius(18)
        .backgroundColor(D_PANEL)
        .border({ width: 1, color: D_LINE })
        }
      }
      .width('100%')
      .padding({
        left: this.isFs ? 0 : 16,
        right: this.isFs ? 0 : 16,
        top: this.isFs ? 0 : 12 + px2vp(this.safeTopPx),
        bottom: this.isFs ? 0 : 32 + px2vp(this.safeBottomPx),
      })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
      }
    .width('100%')
    .height('100%')
    .onAreaChange((oldValue: Area, newValue: Area) => {
      void oldValue;
      /* the root Stack's height in vp — follows the orientation change (see rootH) */
      this.rootH = newValue.height as number;
    })
  }
}