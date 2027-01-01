/*
 * 4K showcase page (2026-12-23) — the playable entry for what fix-4k-hevc-playback verifies.
 *
 * The page carries the two sides of the 4K work:
 *   1) the local codec ladder (4K60 HEVC Main / 4K HEVC / 4K AV1 / 4K VP9, 4 s synthetic clips
 *      from tests/ladder/gen.py — the same files the ohosTest ladder uses), and
 *   2) the real 4K60 HEVC Main 10 source (bbb-4k60-hevc.mp4, ~24 Mbps) served by the local
 *      protocol bed (tests/beds/start-bed.ps1 up → ftp://<host>:2121, account cyp/cyp-pass).
 *      The bed host is editable: emulator reaches the PC at 10.0.2.2, a real device needs the
 *      PC's WLAN IP (and the bed started with -PasvAddress <that IP>).
 *
 * The readout is the same liveness the regression asserts: frames_drawn / frames_dropped from
 * PlayerViewController.status() (the 2.1 status counters, both routed), the state machine's own
 * state / error event, and the 'degraded' / 'recovered' events of the 3.x ladder (a degraded
 * session sheds non-reference frames via AVDISCARD_NONREF; level 2 has no event — the flag
 * stays true, which is why the pill is cleared only by 'recovered' or a new source).
 *
 * 一键巡检 runs the four local clips back to back: per clip, 1.3 s of warm-up then a 2 s window,
 * reporting (drawn2-drawn1)/dt as the measured decode rate.  The clips are 4 s long, so the
 * window stays inside the clip.  The real 4K60 source is picked by hand — it needs the bed up.
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
/* The engine self-registers kernel B on this import (the KernelFFmpeg page's mechanism). */
import '@cy/harmonyos-ffmpeg';
import { PlayerView, PlayerViewController, PlayerState, stateName } from '@cy/harmonyos-player';
import { D_ACCENT, D_ACCENT_SOFT, D_ON_ACCENT, D_TXT, D_SUB, D_MUTED, D_PANEL, D_PANEL_HI,
  D_LINE, D_INPUT, D_WELL, D_BG } from '../common/DemoTheme';
import { setFullscreenOrientation } from '../common/Fullscreen';

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

interface Sample4K {
  key: string;
  title: string;
  spec: string;
  file: string;
  remote: boolean;
}

interface BatchRow {
  key: string;
  title: string;
  drawn: number;
  dropped: number;
  fps: number;
  degraded: boolean;
}

/* The ladder clips are 4 s / 24 fps at 4K (8-bit); the 4K60 rung is 59.94 fps, 240 frames,
 * HEVC Main, crf 26 with B-frames (so the NONREF shed has leaves to shed). */
const SAMPLES: Sample4K[] = [
  { key: 'h265-60', title: '4K60 HEVC', spec: '3840×2160 · 59.94 fps · 4 s · 240 帧', file: 'ladder-4k-h265-60.mp4', remote: false },
  { key: 'h265', title: '4K HEVC', spec: '3840×2160 · 24 fps · 4 s', file: 'ladder-4k-h265.mp4', remote: false },
  { key: 'av1', title: '4K AV1', spec: '3840×2160 · 24 fps · 4 s', file: 'ladder-4k-av1.mp4', remote: false },
  { key: 'vp9', title: '4K VP9', spec: '3840×2160 · 24 fps · 4 s', file: 'ladder-4k-vp9.mp4', remote: false },
  { key: 'bbb', title: '真实 4K60', spec: 'BBB 10 s · Main 10 · 24 Mbps · FTP 测试台', file: 'bbb-4k60-hevc.mp4', remote: true },
];

@Entry
@Component
struct Play4K {
  @State src: string = '';
  @State pickKey: string = '';
  @State degraded: boolean = false;
  /* hwActive is the live decode path the poll reads back (native use_hw) — the metrics line
   * shows 硬解/软解 so the built-in decode chip's effect is observable.  Eligible HEVC here makes
   * the difference visible (software 4K60 lags / degrades; hardware runs smooth). */
  @State hwActive: boolean = false;
  @State stateLine: string = 'Idle';
  @State eventLine: string = '(no events yet)';
  @State metrics: string = 'drawn — · dropped — · — fps · — s';
  @State out: string = '点选片源开始：本地 4K 阶梯，或测试台上的真实 4K60';
  /* Editable: emulator → 10.0.2.2 (the PC's loopback from the guest); real device → the PC's
   * WLAN IP, with the bed started as `start-bed.ps1 up -PasvAddress <ip>`. */
  @State bedHost: string = '10.0.2.2';
  @State rows: BatchRow[] = [];
  @State batchOut: string = '4 项本地片源，每项预热 1.3 s + 测 2 s';
  @State busy: boolean = false;
  /* Immersive window (EntryAbility): the system-bar avoid heights in px, published to AppStorage. */
  @StorageProp('demoSafeTopPx') safeTopPx: number = 0;
  @StorageProp('demoSafeBottomPx') safeBottomPx: number = 0;
  /* Fullscreen (2026-12-22): the host owns the transition (D11 — landscape IS fullscreen). */
  @State isFs: boolean = false;
  @State rootH: number = 0;

  private viewCtrl: PlayerViewController = new PlayerViewController();
  private pollTimer: number = -1;
  private lastDrawn: number = -1;
  private lastTs: number = 0;

  aboutToAppear(): void {
    this.startPoll();
    hilog.info(DOMAIN, TAG, '4k page: 5 sources (%{public}d local)', SAMPLES.length - 1);
  }

  aboutToDisappear(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
    this.viewCtrl.stop();
  }

  private sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
  }

  /* The status readout (2.1): frames_drawn / frames_dropped are optional on PlaybackStatus
   * (kernels that do not count them omit the pair) — -1 marks "not reported". */
  private startPoll(): void {
    if (this.pollTimer >= 0)
      return;
    this.pollTimer = setInterval(() => {
      const st = this.viewCtrl.status();
      const drawn: number = st.frames_drawn !== undefined ? st.frames_drawn : -1;
      const dropped: number = st.frames_dropped !== undefined ? st.frames_dropped : -1;
      const now: number = Date.now();
      let fps: string = '—';
      if (this.lastDrawn >= 0 && drawn >= this.lastDrawn && now > this.lastTs)
        fps = ((drawn - this.lastDrawn) * 1000 / (now - this.lastTs)).toFixed(1);
      this.lastDrawn = drawn;
      this.lastTs = now;
      const pos: string = (st.position_us / 1e6).toFixed(2);
      const dur: string = st.duration_us > 0 ? (st.duration_us / 1e6).toFixed(1) : '—';
      this.hwActive = this.viewCtrl.hwDecodeActive();
      this.metrics = `drawn ${drawn} · dropped ${dropped} · ${fps} fps · ${pos}/${dur} s · ${this.hwActive ? '硬解' : '软解'}`;
    }, 500);
  }

  /* The ladder clips ship in rawfile; the first use copies them into the sandbox so the native
   * side gets a plain path (the same staging the other demo pages do for golden.mp4). */
  private ensureLocal(name: string): string {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const dst = ctx.filesDir + '/' + name;
    if (!fs.accessSync(dst)) {
      const data = ctx.resourceManager.getRawFileContentSync(name);
      const fd = fs.openSync(dst, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      fs.writeSync(fd.fd, data.buffer as ArrayBuffer);
      fs.closeSync(fd);
      hilog.info(DOMAIN, TAG, '4k copied rawfile %{public}s', name);
    }
    return dst;
  }

  private srcFor(s: Sample4K): string {
    if (s.remote)
      return `ftp://cyp:cyp-pass@${this.bedHost}:2121/${s.file}`;
    return this.ensureLocal(s.file);
  }

  private titleOf(key: string): string {
    for (const s of SAMPLES)
      if (s.key === key)
        return s.title;
    return '';
  }

  /* Switch the source and make sure it starts.  A different src is the @Watch's job (open →
   * prepared → autoplay); the SAME src produces no @Watch, so a re-pick after the 4 s clip ended
   * (state Completed) or after a stop (Idle) needs the controller — its playOrOpen re-opens from
   * Idle / Stopped / Completed / Error.  A session that is already playing is left alone. */
  private startSource(s: Sample4K): void {
    const prev: string = this.src;
    const next: string = this.srcFor(s);
    this.pickKey = s.key;
    this.degraded = false;
    this.eventLine = '(opening)';
    this.lastDrawn = -1;
    this.src = next;
    if (next === prev) {
      const st: PlayerState = this.viewCtrl.state();
      if (st !== PlayerState.Playing && st !== PlayerState.Preparing)
        this.viewCtrl.play();
    }
  }

  private pick(s: Sample4K): void {
    if (this.busy) {
      this.out = '巡检进行中，等它跑完再选片源';
      return;
    }
    try {
      this.startSource(s);
      this.out = '选中：' + s.title + ' → ' + this.src;
      hilog.info(DOMAIN, TAG, '4k pick %{public}s -> %{public}s', s.key, this.src);
    } catch (e) {
      this.out = '打开失败：' + (e as Error).message;
      hilog.warn(DOMAIN, TAG, '4k pick %{public}s failed: %{public}s', s.key, (e as Error).message);
    }
  }

  /* One clip: change the source (the view opens it; autoplay starts on 'prepared'), let the
   * first second pass, then sample the counters across a 2 s window.  Stop when done — the next
   * pick starts from Idle. */
  private async measure(s: Sample4K): Promise<void> {
    this.startSource(s);
    await this.sleep(1300);
    const a = this.viewCtrl.status();
    const d0: number = a.frames_drawn !== undefined ? a.frames_drawn : 0;
    const p0: number = a.frames_dropped !== undefined ? a.frames_dropped : 0;
    const t0: number = Date.now();
    await this.sleep(2000);
    const b = this.viewCtrl.status();
    const d1: number = b.frames_drawn !== undefined ? b.frames_drawn : 0;
    const p1: number = b.frames_dropped !== undefined ? b.frames_dropped : 0;
    const dt: number = Math.max(1, Date.now() - t0);
    const row: BatchRow = {
      key: s.key, title: s.title, drawn: d1 - d0, dropped: p1 - p0,
      fps: (d1 - d0) * 1000 / dt, degraded: this.degraded,
    };
    this.rows = this.rows.concat([row]);
    this.out = `${row.title}：${row.fps.toFixed(1)} fps，drawn +${row.drawn}，dropped +${row.dropped}` +
      (row.degraded ? '（降级中）' : '');
    hilog.info(DOMAIN, TAG, '4k batch %{public}s drawn+%{public}d dropped+%{public}d fps=%{public}s degraded=%{public}s',
      s.key, row.drawn, row.dropped, row.fps.toFixed(1), String(row.degraded));
    this.viewCtrl.stop();
    await this.sleep(500);
  }

  private async runBatch(): Promise<void> {
    if (this.busy)
      return;
    this.busy = true;
    this.rows = [];
    this.batchOut = '巡检中…（4 项 × 3.3 s）';
    try {
      for (const s of SAMPLES) {
        if (!s.remote)
          await this.measure(s);
      }
      this.batchOut = '巡检完成 — 4 项（见下）';
    } catch (e) {
      this.batchOut = '巡检中断：' + (e as Error).message;
    }
    this.busy = false;
  }

  private toggleFullscreen(): void {
    this.isFs = !this.isFs;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    setFullscreenOrientation(ctx, this.isFs);
    hilog.info(DOMAIN, TAG, '4k page: fullscreen -> %{public}s', this.isFs.toString());
  }

  onBackPress(): boolean {
    if (this.isFs) {
      this.toggleFullscreen();
      return true;
    }
    return false;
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

  /* The sample chips read this.pickKey directly; the ForEach key carries the selection bit so
   * the rebuilt item picks up the new style (a by-value @Builder param would stay stale). */
  @Builder
  Chips() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(SAMPLES, (s: Sample4K) => {
        Column({ space: 2 }) {
          Text(s.title).fontSize(13).fontWeight(FontWeight.Medium)
            .fontColor(this.pickKey === s.key ? D_ACCENT : D_TXT)
          Text(s.spec).fontSize(10).fontColor(D_MUTED)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .margin({ right: 8, bottom: 8 })
        .borderRadius(12)
        .backgroundColor(this.pickKey === s.key ? D_ACCENT_SOFT : D_PANEL_HI)
        .border({ width: 1, color: this.pickKey === s.key ? D_ACCENT : D_LINE })
        .onClick(() => { this.pick(s); })
      }, (s: Sample4K) => s.key + (this.pickKey === s.key ? '#1' : '#0'))
    }
    .width('100%')
  }

  @Builder
  MetricsWell() {
    Column({ space: 6 }) {
      Text(this.metrics)
        .fontSize(12).fontColor(D_TXT).width('100%')
      Row({ space: 8 }) {
        Text('state: ' + this.stateLine).fontSize(11).fontColor(D_MUTED)
        Blank()
        Text(this.degraded ? '降级：是' : '降级：否')
          .fontSize(11)
          .fontColor(this.degraded ? '#FFB74D' : D_ACCENT)
          .padding({ left: 10, right: 10, top: 3, bottom: 3 })
          .borderRadius(999)
          .backgroundColor(this.degraded ? '#26FFB74D' : D_ACCENT_SOFT)
      }
      .width('100%')
      Text('event: ' + this.eventLine).fontSize(11).fontColor(D_MUTED).width('100%')
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(10)
    .backgroundColor(D_WELL)
  }

  @Builder
  OutWell() {
    Text(this.out)
      .fontSize(12).fontColor(D_SUB).width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10).backgroundColor(D_WELL)
  }

  @Builder
  BatchWell() {
    Text(this.batchOut)
      .fontSize(12).fontColor(D_SUB).width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10).backgroundColor(D_WELL)
  }

  @Builder
  BatchRows() {
    Column({ space: 6 }) {
      ForEach(this.rows, (r: BatchRow) => {
        Row({ space: 6 }) {
          Text(r.title).fontSize(12).fontColor(D_TXT).width(82)
          Text(`${r.fps.toFixed(1)} fps · +${r.drawn} / 丢 ${r.dropped}`)
            .fontSize(11).fontColor(D_SUB).layoutWeight(1)
          Text(r.degraded ? '降级' : '正常')
            .fontSize(11).fontColor(r.degraded ? '#FFB74D' : D_ACCENT)
        }
        .width('100%')
      }, (r: BatchRow) => r.key)
    }
    .width('100%')
  }

  build() {
    Stack() {
      /* Background layer only — expanded under the system bars (immersive); the content
       * stays inside the safe area. */
      Column()
        .width('100%').height('100%')
        .linearGradient({ angle: 180, colors: D_BG })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Scroll() {
        Column({ space: 14 }) {
          if (!this.isFs) {
            Row({ space: 12 }) {
              Column() {
                Image($r('app.media.ic_cy_back')).width(18).height(18).fillColor(D_TXT)
              }
              .width(38).height(38).borderRadius(12).backgroundColor(D_PANEL_HI)
              .justifyContent(FlexAlign.Center)
              .border({ width: 1, color: D_LINE })
              .onClick(() => router.back())

              Column({ space: 2 }) {
                Text('4K 专项测试').fontSize(20).fontWeight(FontWeight.Bold).fontColor(D_TXT)
                Text('4K60 HEVC · 4K 阶梯 · 真实 4K60 片源').fontSize(12).fontColor(D_MUTED)
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Text('4K60').fontSize(11).fontColor(D_ACCENT)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .borderRadius(999).backgroundColor(D_ACCENT_SOFT)
            }
            .width('100%')
          }

          /* ── Player card ── */
          Column({ space: 10 }) {
            if (!this.isFs) {
              this.SectionTitle('片源', '点选即播 · 本地 rawfile + 测试台 FTP')
              Row({ space: 8 }) {
                Text('测试台').fontSize(12).fontColor(D_MUTED).width(42)
                Column() {
                  this.Field(this.bedHost, 'bed host（模拟器 10.0.2.2，真机填宿主 WLAN IP）',
                    (v: string) => { this.bedHost = v; })
                }.layoutWeight(1)
              }.width('100%')
              this.Chips()
            }

            Column() {
              /* NOT defaultInstance: Index's own PlayerView owns handle 0 for the life of the
               * app (router.pushUrl keeps Index alive — aboutToDisappear does not fire), so a
               * second default-owner here would be rejected by the single-owner rule
               * ("the default instance already has an owner").  The registry path (bind → 1+)
               * is what KernelFFmpeg/KernelSystem use, and status() carries the same
               * frames_drawn / frames_dropped pair on both routes. */
              PlayerView({
                src: this.src, autoplay: true, title: this.titleOf(this.pickKey),
                subtitle: '4K 专项 · FFmpeg 内核', showControls: true,
                controller: this.viewCtrl,
                callbacks: {
                  onBack: () => {
                    if (this.isFs) {
                      this.toggleFullscreen();
                    } else {
                      router.back();
                    }
                  },
                  onFullscreen: () => { this.toggleFullscreen(); },
                  onStateChange: (s: PlayerState) => {
                    this.stateLine = stateName(s);
                  },
                  onEvent: (type: string, code: number, message: string) => {
                    this.eventLine = type + (message ? ' · ' + message : '');
                    if (type === 'degraded') {
                      this.degraded = true;
                      hilog.info(DOMAIN, TAG, '4k degraded code=%{public}d %{public}s', code, message);
                    } else if (type === 'recovered') {
                      this.degraded = false;
                      hilog.info(DOMAIN, TAG, '4k recovered %{public}s', message);
                    } else if (type === 'error') {
                      hilog.warn(DOMAIN, TAG, '4k error code=%{public}d %{public}s', code, message);
                    }
                  },
                },
              })
                .width('100%')
                .height('100%')
            }
            .width('100%')
            .height(this.isFs ? (this.rootH > 0 ? this.rootH : 280) : 230)
            .borderRadius(this.isFs ? 0 : 16)
            .clip(true)
            .border({ width: this.isFs ? 0 : 1, color: D_LINE })

            if (!this.isFs) {
              this.MetricsWell()

              Row({ space: 10 }) {
                this.PillButton('播放 / 暂停', true, () => {
                  if (!this.src) {
                    this.out = '先点选一个片源';
                    return;
                  }
                  this.viewCtrl.play();
                  this.out = '播放 / 暂停：' + this.titleOf(this.pickKey) + '（当前 ' + this.stateLine + '）';
                  hilog.info(DOMAIN, TAG, '4k play/pause %{public}s state=%{public}s',
                    this.pickKey, this.stateLine);
                })
                this.PillButton('停止', false, () => {
                  this.viewCtrl.stop();
                  this.out = '已停止';
                })
              }
              .width('100%')

              /* Decode is the SDK's built-in chip on the player panel (ControlPanel) — this page
               * writes no decode UI; the metrics line above shows 硬解/软解 so the switch's effect
               * is observable (software 4K60 lags, hardware runs smooth). */
              Text('解码切换在播放器面板的内置「硬解」按钮；上方读数显示实际走硬解还是软解')
                .fontSize(11).fontColor(D_MUTED).width('100%').maxLines(2)

              this.OutWell()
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

          if (!this.isFs) {
            /* ── 一键巡检 ── */
            Column({ space: 10 }) {
              this.SectionTitle('4K 巡检', '本地 4 项 · 顺序播')
              Row({ space: 8 }) {
                this.ActionBtn(this.busy ? '巡检中…' : '一键巡检', () => { this.runBatch(); })
                Text('4K60 HEVC 应接近 59.94 fps（软解上限以内）').fontSize(11).fontColor(D_MUTED)
                  .layoutWeight(1).maxLines(2)
              }
              .width('100%')
              this.BatchWell()
              this.BatchRows()
            }
            .width('100%')
            .padding(14)
            .borderRadius(18)
            .backgroundColor(D_PANEL)
            .border({ width: 1, color: D_LINE })

            /* ── 说明 ── */
            Column({ space: 8 }) {
              this.SectionTitle('说明', 'fix-4k-hevc-playback')
              Text('· 降级：软解按丢帧率切 NONREF（跳非参考帧）并自动恢复；degraded / recovered 事件驱动上面的状态，' +
                'seek 成功也会清掉降级并补一次 recovered。')
                .fontSize(12).fontColor(D_SUB).width('100%')
              Text('· 真实 4K60 片源走本地协议测试台：tests/beds/start-bed.ps1 up（ftp 2121 / sftp 2222 / smb 4445，' +
                '账号 cyp / cyp-pass）；模拟器填 10.0.2.2，真机填宿主 WLAN IP 并用 -PasvAddress 起台。')
                .fontSize(12).fontColor(D_SUB).width('100%')
              Text('· 4K 阶梯是合成片源（tests/ladder/gen.py）：4 s / 24 fps 三档 + 4 s / 59.94 fps 240 帧的 HEVC Main 档；' +
                '真实 4K60 是 BBB 明流裁前 10 s（48.7 MB，入库 tests/beds/media）。')
                .fontSize(12).fontColor(D_SUB).width('100%')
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
      this.rootH = newValue.height as number;
    })
  }
}