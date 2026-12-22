/*
 * player-ui-polish 1.1/1.2 — the icon wall: the spike + batch verification surface.
 * Every ic_cy_* SVG ships in the cyplayer HAR; this page references them by name from the
 * DEMO module, which proves the HAR→HAP resource merge resolves, and the tint button proves
 * Image.fillColor() recolors the fill-path redraws (the reason the Lucide originals were
 * converted stroke→fill — fillColor does not touch stroke).
 */
import { router } from '@kit.ArkUI';
import { D_ACCENT, D_ON_ACCENT, D_TXT, D_MUTED, D_PANEL, D_PANEL_HI, D_LINE, D_BG } from '../common/DemoTheme';

interface IconCell {
  name: string;
  res: Resource;
}

const CELLS: IconCell[] = [
  { name: 'back', res: $r('app.media.ic_cy_back') },
  { name: 'play', res: $r('app.media.ic_cy_play') },
  { name: 'pause', res: $r('app.media.ic_cy_pause') },
  { name: 'replay', res: $r('app.media.ic_cy_replay') },
  { name: 'fullscreen', res: $r('app.media.ic_cy_fullscreen') },
  { name: 'lock', res: $r('app.media.ic_cy_lock') },
  { name: 'unlock', res: $r('app.media.ic_cy_unlock') },
  { name: 'preview', res: $r('app.media.ic_cy_preview') },
  { name: 'more', res: $r('app.media.ic_cy_more') },
  { name: 'cast', res: $r('app.media.ic_cy_cast') },
  { name: 'screenshot', res: $r('app.media.ic_cy_screenshot') },
  { name: 'next', res: $r('app.media.ic_cy_next') },
  { name: 'close', res: $r('app.media.ic_cy_close') },
  { name: 'check', res: $r('app.media.ic_cy_check') },
  { name: 'sun', res: $r('app.media.ic_cy_sun') },
  { name: 'volume', res: $r('app.media.ic_cy_volume') },
  { name: 'rewind', res: $r('app.media.ic_cy_rewind') },
  { name: 'fastforward', res: $r('app.media.ic_cy_fastforward') },
];

const TINTS: string[] = ['#FFFFFF', '#3ddc97', '#FF5252'];

@Entry
@Component
struct IconWall {
  @State tintIndex: number = 0;
  /* Immersive window (EntryAbility): the system-bar avoid heights in px, published to AppStorage. */
  @StorageProp('demoSafeTopPx') safeTopPx: number = 0;
  @StorageProp('demoSafeBottomPx') safeBottomPx: number = 0;

  build() {
    Stack() {
      /* Background layer only — expanded under the system bars (immersive); the content
       * stays inside the safe area. */
      Column()
        .width('100%').height('100%')
        .linearGradient({ angle: 180, colors: D_BG })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Column() {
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
          Text('内置矢量图标').fontSize(20).fontWeight(FontWeight.Bold).fontColor(D_TXT)
          Text('Lucide fill 重绘 · 随 HAR 资源合并').fontSize(12).fontColor(D_MUTED)
        }
        .alignItems(HorizontalAlign.Start)

        Blank()

        Text(CELLS.length + ' 枚').fontSize(11).fontColor(D_ACCENT)
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .borderRadius(999).backgroundColor('#2E3ddc97')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 6 })

      /* ── Hero preview + tint selector (the fillColor proof) ── */
      Column({ space: 12 }) {
        Column() {
          Image($r('app.media.ic_cy_play')).width(56).height(56).fillColor(TINTS[this.tintIndex])
        }
        .width(112).height(112).borderRadius(30).backgroundColor(D_PANEL_HI)
        .justifyContent(FlexAlign.Center)
        .border({ width: 1, color: D_LINE })

        Row({ space: 16 }) {
          ForEach(TINTS, (t: string) => {
            Column({ space: 5 }) {
              Column() {
                Image($r('app.media.ic_cy_check')).width(14).height(14).fillColor(D_ON_ACCENT)
                  .opacity(t === TINTS[this.tintIndex] ? 1 : 0)
              }
              .width(30).height(30).borderRadius(15).backgroundColor(t)
              .justifyContent(FlexAlign.Center)
              .border({ width: 2, color: t === TINTS[this.tintIndex] ? D_TXT : Color.Transparent })

              Text(t.toUpperCase()).fontSize(9)
                .fontColor(t === TINTS[this.tintIndex] ? D_TXT : D_MUTED)
            }
            .onClick(() => { this.tintIndex = TINTS.indexOf(t); })
          }, (t: string) => t)
        }
      }
      .width('100%')
      .padding({ top: 10, bottom: 12 })

      /* ── The wall: 18 cells, tinted by the selector above ── */
      Column() {
        Column() {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
            ForEach(CELLS, (c: IconCell) => {
              Column({ space: 8 }) {
                Image(c.res).width(26).height(26).fillColor(TINTS[this.tintIndex])
                Text(c.name).fontSize(10).fontColor(D_MUTED).maxLines(1)
              }
              .width('23%').height(72)
              .justifyContent(FlexAlign.Center)
              .borderRadius(14)
              .backgroundColor(D_PANEL)
              .border({ width: 1, color: D_LINE })
              .margin({ bottom: 8 })
            }, (c: IconCell) => c.name)
          }
          .width('100%')
        }
        .width('100%')
        .layoutWeight(1)
        .padding(12)
        .borderRadius(18)
        .backgroundColor(D_PANEL_HI)
        .border({ width: 1, color: D_LINE })
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 16, right: 16, bottom: 16 })
    }
    .width('100%').height('100%')
      .padding({ top: px2vp(this.safeTopPx), bottom: px2vp(this.safeBottomPx) })
      }
    .width('100%').height('100%')
  }
}