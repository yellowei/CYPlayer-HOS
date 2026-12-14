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
import { PlayerView } from '@cy/harmonyos-ffmpeg-player';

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
  private data: ListData = new ListData();
  private fixture: string = '';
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
    Column() {
      Text('CYPlayer — list demo (the 主打场景)').fontSize(16).margin(8)
      Text(this.status).fontSize(12).fontColor('#666666').margin({ bottom: 8 })
      List() {
        LazyForEach(this.data, (i: number) => {
          ListItem() {
            Column() {
              Text('item ' + i).fontSize(14).fontColor('#FF0000').margin(4)
              /* The component owns the surface, the panel and the recycling contract; the
               * page only says whether the item is on screen. */
              PlayerView({ src: this.fixture, active: this.vis[i], title: 'item ' + i })
                .width('100%')
                .height(260)
            }
          }
          .onVisibleAreaChange([0.0, 1.0], (_expanding: boolean, ratio: number) => {
            this.setVisible(i, ratio > 0.0);
          })
        }, (i: number) => 'demo_item_' + i)
      }
      .width('100%').layoutWeight(1)
      .cachedCount(0)
      Button('back').margin(8).onClick(() => router.back())
    }
    .width('100%').height('100%')
  }
}
