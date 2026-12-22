/*
 * Task 4.3 — the demo list page (the source project's 主打场景), assembled from PlayerView.
 *
 * THE PAGE'S PART IS NOW SMALL ON PURPOSE.  Task 4.2 put the recycling contract INSIDE the
 * component: `active` false stops the player and releases its surface, true re-binds and
 * re-opens at the survived position (task 1.3's clock fix).  What is left for the page is the
 * one thing the library cannot know — which items are on screen.  That answer is the ratio
 * callback (`ListItem.onVisibleAreaChange`), measured 2026-12-05: a scrolled-out LazyForEach
 * item fires no onDisAppear here, so the mount edges cannot be the signal (six items scrolled
 * to the bottom produced five ENTERs and zero LEAVEs; the ratio paired every edge).
 *
 * `cachedCount(0)` keeps the mount set equal to the visible set — this emulator's measured
 * capacity is ~1-2 concurrent players (4.1's records); on a real device the list shows more.
 *
 * Measured 2026-12-05 on the emulator: a fast fling back up opened every item it crossed
 * (item 2/1/0 each started and stopped, 700 ms apiece), which is why the ENTER edge is
 * debounced by `dwellMs` here and not inside the library — dwell is a page policy.
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { PlayerView, PlayerViewController } from '@cy/harmonyos-player';
import { D_ACCENT, D_TXT, D_SUB, D_MUTED, D_PANEL_HI, D_LINE, D_BG } from '../common/DemoTheme';
import { setFullscreenOrientation } from '../common/Fullscreen';

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

class ListData implements IDataSource {
  private total = 6;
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
struct ListDemo {
  @State status: string = '(policy: play on enter, stop on leave)';
  @State vis: boolean[] = [false, false, false, false, false, false];
  /* Immersive window (EntryAbility): the system-bar avoid heights in px, published to AppStorage. */
  @StorageProp('demoSafeTopPx') safeTopPx: number = 0;
  @StorageProp('demoSafeBottomPx') safeBottomPx: number = 0;
  /* Fullscreen (2026-12-22): the host owns the transition — the clicked item's card becomes the
   * whole window (the other items leave the list via Visibility.None), the page chrome hides
   * and the window turns to landscape.  rootH = the root Stack's height in vp. */
  @State isFs: boolean = false;
  @State fsIndex: number = -1;
  @State rootH: number = 0;
  private data: ListData = new ListData();
  private fixture: string = '';
  /* player-ui-polish 2.5: one controller per item — the next-episode entry's wiring needs
   * the item's OWN position (registry instances; the default-only playbackStatus() would
   * answer the wrong player). */
  private ctrls: PlayerViewController[] = [
    new PlayerViewController(), new PlayerViewController(), new PlayerViewController(),
    new PlayerViewController(), new PlayerViewController(), new PlayerViewController(),
  ];
  /* Dwell debounce.  A fling drags item after item across the edge and each ENTER costs one
   * open (~700 ms, measured); without this the list queued six opens to show two pictures.
   * 220 ms is longer than a fling pass-over and shorter than a person's pause. */
  private dwellMs: number = 220;
  private timers: number[] = [0, 0, 0, 0, 0, 0];
  private wanted: boolean[] = [false, false, false, false, false, false];

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (ctx && ctx.filesDir) {
      const dst = ctx.filesDir + '/golden.mp4';
      if (!fs.accessSync(dst)) {
        const data = ctx.resourceManager.getRawFileContentSync('golden.mp4');
        const file = fs.openSync(dst, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        fs.writeSync(file.fd, data.buffer as ArrayBuffer);
        fs.closeSync(file.fd);
      }
      this.fixture = dst;
    }
    this.status = 'fixture staged: ' + (this.fixture ? 'ok' : 'MISSING');
  }

  /* The visible set — the page's only piece of the policy.  Enter is delayed by the dwell so a
   * fling does not open every picture it passes; leave is immediate, because holding a surface
   * that is off screen is never right. */
  private toggleFullscreen(i: number): void {
    if (this.isFs && this.fsIndex === i) {
      this.isFs = false;
      this.fsIndex = -1;
    } else {
      this.fsIndex = i;
      this.isFs = true;
    }
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    setFullscreenOrientation(ctx, this.isFs);
    hilog.info(DOMAIN, TAG, 'panel: fullscreen item %{public}d -> %{public}s', i, this.isFs.toString());
  }

  /* System back (2026-12-22): fullscreen exits first, then the page goes back. */
  onBackPress(): boolean {
    if (this.isFs) {
      this.toggleFullscreen(this.fsIndex);
      return true;
    }
    return false;
  }

  private setVisible(i: number, v: boolean): void {
    this.wanted[i] = v;
    if (this.timers[i] !== 0) {
      clearTimeout(this.timers[i]);
      this.timers[i] = 0;
    }
    if (!v) {
      this.setActive(i, false, 'LEAVE -> stop');
      return;
    }
    this.timers[i] = setTimeout(() => {
      this.timers[i] = 0;
      if (this.wanted[i])
        this.setActive(i, true, 'ENTER -> play');
    }, this.dwellMs);
  }

  /* A fresh array is what makes @State notice; mutating the old one would leave the components'
   * `active` at its old value. */
  private setActive(i: number, v: boolean, why: string): void {
    if (this.vis[i] === v)
      return;
    const next: boolean[] = this.vis.slice();
    next[i] = v;
    this.vis = next;
    hilog.info(DOMAIN, TAG, 'visibility: item %{public}d %{public}s', i, why);
    this.status = 'item ' + i + (v ? ': playing (enter edge)' : ': stopped (leave edge)');
  }

  build() {
    Stack() {
      /* Background layer only — expanded under the system bars (immersive); the content
       * stays inside the safe area. */
      Column()
        .width('100%').height('100%')
        .linearGradient({ angle: 180, colors: D_BG })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Column() {
        /* 2026-12-22 (fullscreen): the header and the status pill leave the screen while an
         * item is fullscreen; only that item's card stays. */
        if (!this.isFs) {
        /* ── Header: round back button + title + subtitle ── */
      Row({ space: 12 }) {
        Column() {
          Image($r('app.media.ic_cy_back')).width(18).height(18).fillColor(D_TXT)
        }
        .width(38).height(38).borderRadius(12).backgroundColor(D_PANEL_HI)
        .justifyContent(FlexAlign.Center)
        .border({ width: 1, color: D_LINE })
        .onClick(() => router.back())

        Column({ space: 2 }) {
          Text('列表场景').fontSize(20).fontWeight(FontWeight.Bold).fontColor(D_TXT)
          Text('滑动自动播放 · 离开自动停止').fontSize(12).fontColor(D_MUTED)
        }
        .alignItems(HorizontalAlign.Start)

        Blank()
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 8 })

      /* ── Live status pill: the page policy's current decision ── */
      Column() {
        Row({ space: 6 }) {
          Column().width(6).height(6).borderRadius(3).backgroundColor(D_ACCENT)
          Text(this.status).fontSize(12).fontColor(D_SUB).layoutWeight(1).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 8, bottom: 8 })
        .borderRadius(12)
        .backgroundColor(D_PANEL_HI)
        .border({ width: 1, color: D_LINE })
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
      .margin({ bottom: 4 })
      }

      List() {
        LazyForEach(this.data, (i: number) => {
          ListItem() {
            Column({ space: this.isFs ? 0 : 6 }) {
              if (!this.isFs) {
                Row({ space: 6 }) {
                  Text('item ' + i).fontSize(12).fontColor(D_MUTED)
                  Blank()
                  Text(this.vis[i] ? 'playing' : 'idle')
                    .fontSize(11)
                    .fontColor(this.vis[i] ? D_ACCENT : D_MUTED)
                }
                .width('100%')
              }

              /* The component owns the surface, the panel and the recycling contract; the
               * page only says whether the item is on screen. */
              Column() {
                PlayerView({ src: this.fixture, active: this.vis[i], title: 'item ' + i,
                  subtitle: '列表场景 · demo', controller: this.ctrls[i],
                  callbacks: {
                    /* player-ui-polish 2.5: providing onNext makes the panel's next button
                     * appear; the demo's "next episode" skips +60 s on THIS item's clock. */
                    onNext: () => {
                      const c = this.ctrls[i];
                      c.seekTo(c.status().position_us + 60_000_000);
                      this.status = 'item ' + i + ': next (+60 s)';
                    },
                    /* 2026-12-22: fullscreen of THIS item — the page's own transition. */
                    onFullscreen: () => { this.toggleFullscreen(i); },
                    /* 2026-12-22: the panel's top-left back — exit fullscreen first, else leave */
                    onBack: () => {
                      if (this.isFs) {
                        this.toggleFullscreen(this.fsIndex);
                      } else {
                        router.back();
                      }
                    },
                  } })
                  .width('100%')
                  .height('100%')
              }
              .width('100%')
              .height(this.isFs && this.fsIndex === i ? (this.rootH > 0 ? this.rootH : 252) : 252)
              .borderRadius(this.isFs && this.fsIndex === i ? 0 : 16)
              .clip(true)
              .border({ width: this.isFs && this.fsIndex === i ? 0 : 1,
                color: this.vis[i] ? '#593ddc97' : D_LINE })
            }
            .padding({
              left: this.isFs ? 0 : 16, right: this.isFs ? 0 : 16,
              top: this.isFs ? 0 : 6, bottom: this.isFs ? 0 : 10,
            })
          }
          .visibility(this.isFs && this.fsIndex !== i ? Visibility.None : Visibility.Visible)
          .onVisibleAreaChange([0.0, 1.0], (_expanding: boolean, ratio: number) => {
            this.setVisible(i, ratio > 0.0);
          })
        }, (i: number) => 'demo_item_' + i)
      }
      .width('100%').layoutWeight(1)
      .cachedCount(0)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%').height('100%')
      .padding({
        top: this.isFs ? 0 : px2vp(this.safeTopPx),
        bottom: this.isFs ? 0 : px2vp(this.safeBottomPx),
      })
      }
    .width('100%').height('100%')
    .onAreaChange((oldValue: Area, newValue: Area) => {
      void oldValue;
      /* the root Stack's height in vp — the fullscreen item card's height follows it */
      this.rootH = newValue.height as number;
    })
  }
}