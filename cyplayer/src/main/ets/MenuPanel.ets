/*
 * Task 3.3's data-driven menu panel — the ui-layer spec's 更多设置面板（数据驱动）requirement.
 * The split the panel and the gesture layer established: MenuModel is the pure logic (the
 * spec's scenarios run against it in ohosTest), the @Component below is thin ArkUI over it.
 *
 * THE SPEC'S SHAPE, verbatim: the host builds the FIRST-LEVEL menu from an array of
 * 「标题 + 图标 + 点击动作」 entries; entries can carry SECOND-LEVEL sub-items (with a top
 * title); the panel supports a BOTTOM SLIDER AREA.  Speed levels and clarity levels are
 * host-supplied entries, NOT panel constants — the model stores what it is given and the
 * component renders exactly that (the scenario: two custom entries, one with sub-items →
 * two first-level items, click enters the second level, actions fire individually).
 *
 * The clarity path's extra contract is settings-api's 清晰度选择回调 requirement: the
 * CURRENT-LEVEL callback (the host answers which index was last selected — the panel marks
 * that one) and the selection going through the host's callback to the business layer.
 * 倍速与清晰度切换 SHALL 即时生效 — the action firing IS the immediate effect; the model
 * fires it synchronously, no queue.  无缝切换（不重置播放位置）is the SWITCH's contract, not
 * the panel's — the panel reports the choice; the demo wires it to the HLS ladder (the
 * playlist-built variant list — design line 158: avformat's stream list cannot serve it).
 *
 * The slider area is generic on purpose (the spec names no semantics): value + range + an
 * onChange the host wires; the host decides what it drives.
 */

import { BreakpointTracker, BreakpointTier, LayoutPanel, layoutFor } from './Breakpoint';
import { attachBreakpoint } from './BreakpointObserver';
import { UiStyle, resolveUi, uiDefault } from './UiSettings';
import { StyleIcon } from './StyleIcon';   /* player-ui-polish 3.1 (D4): the sheet chrome's icons */
import { KernelCaps } from './PlayerKernel';   /* task 5.2: the capability gate reads the kernel's answer */

export interface MenuSubItem {
  title: string;
  icon: string;
  action: () => void;
}

/* player-ui-design 3.1 (D-design6): the presentation vocabulary the design adds on top of the
 * data-driven menu — 'tabs' makes the FIRST level a persistent tab bar (the selected entry's
 * sub-items render beneath it); 'chips'/'grid' render an entry's sub-items as a pill row /
 * episode grid (3.2); 'rows' (default) is today's look. */
export type MenuLayout = 'tabs' | 'chips' | 'grid' | 'rows';

export interface MenuEntry {
  title: string;
  icon: string;
  action?: () => void;          /* a leaf entry's click fires this — 即时生效 */
  subItems?: MenuSubItem[];     /* an entry WITH sub-items is enterable (点击进二级); its own
                                   * click navigates, it does not fire an action */
  subTitle?: string;            /* the second level's top title (带顶部标题) */
  requires?: string;            /* task 5.2 (the shared-UI gate): the capability key the
                                   * instance must answer true — else the entry is hidden */
  layout?: MenuLayout;          /* player-ui-design 3.1 (D-design6): how this entry presents —
                                   * see MenuLayout.  Default 'rows' = today's look. */
}

export interface MenuSlider {
  min: number;
  max: number;
  value: number;
  onChange: (v: number) => void;   /* fires on change — the host decides what it drives */
}

export class MenuModel {
  entries: MenuEntry[] = [];
  slider: MenuSlider | null = null;
  openIndex: number = -1;              /* -1 = first level; >= 0 = inside that entry's sub-items */
  /* refine-player-ux 4.3: the open state now lives HERE, not only in a host's @State — the
   * more button's path (PlayerView's onMore) flips it, and the test drives the same call the
   * component's more button ends up making.  onOpenChange mirrors it for hosts that render. */
  open: boolean = false;
  onOpenChange: ((open: boolean) => void) | null = null;
  private currentCb: (() => number) | null = null;   /* settings-api: the last-selected index */
  private kernelCaps: KernelCaps | null = null;      /* task 5.2: the gate's answer (null = no gate) */

  toggleOpen(): void {
    this.open = !this.open;
    if (this.onOpenChange)
      this.onOpenChange(this.open);
  }

  /* player-ui-design 3.1 (D-design6): open the sheet AT a tab — 2.2's quick entries use this
   * (a 倍速 quick entry opens the menu with the 倍速 tab already selected).  In tabs mode
   * openIndex is the SELECTED tab (the bar stays visible); in rows mode it is the drill-down
   * level (the first level hides) — the same field, the component reads it per mode. */
  openAt(tabIndex: number): void {
    this.open = true;
    this.openIndex = tabIndex;
    if (this.onOpenChange)
      this.onOpenChange(this.open);
  }

  setEntries(entries: MenuEntry[]): void { this.entries = entries; }
  setSlider(slider: MenuSlider | null): void { this.slider = slider; }
  setCurrentCallback(cb: (() => number) | null): void { this.currentCb = cb; }
  setKernelCaps(caps: KernelCaps | null): void { this.kernelCaps = caps; }

  /* Task 5.2 (the spec's 面板项按内核能力降级): entries that REQUIRE a capability the
   * instance lacks are hidden (隐藏 — the gate's chosen half); the rest are normal.  With no
   * caps set the list is the plain entries — the 3.3 tests' indices never shift. */
  private capOk(key: string): boolean {
    if (!this.kernelCaps)
      return true;
    const c = this.kernelCaps;
    switch (key) {
      case 'clarity': return c.clarity;
      case 'subtitleSwitch': return c.subtitleSwitch;
      case 'hardwareDecode': return c.hardwareDecode;
      case 'bufferWindow': return c.bufferWindow;
      case 'deinterlace': return c.deinterlace;
      default: return true;   /* unknown key — nothing gates it */
    }
  }

  visibleEntries(): MenuEntry[] {
    return this.entries.filter((e: MenuEntry): boolean => !e.requires || this.capOk(e.requires));
  }

  /* The host's answer, for the component's check mark.  -1 = the host says nothing is current. */
  currentLevel(): number { return this.currentCb ? this.currentCb() : -1; }

  /* A first-level click: enter if it has sub-items, fire if it is a leaf (the spec's
   * 点击进二级 / 动作各自触发 split). */
  click(index: number): string {
    const e = this.visibleEntries()[index];   /* the component's index is the VISIBLE list's */
    if (!e)
      return '';
    if (e.subItems && e.subItems.length > 0) {
      this.openIndex = index;
      return 'entered';
    }
    if (e.action) {
      e.action();
      return 'fired';
    }
    return '';
  }

  /* Returns 'fired' when a sub-item's action ran — the component closes the sheet on that
   * (4.3: 即时生效 then 收起, the VLC shape).  '' = nothing to fire. */
  clickSub(index: number, subIndex: number): string {
    const e = this.visibleEntries()[index];
    const s = e && e.subItems ? e.subItems[subIndex] : null;
    if (s && s.action) {
      s.action();
      return 'fired';
    }
    return '';
  }

  back(): void { this.openIndex = -1; }

  slide(v: number): void {
    if (this.slider && this.slider.onChange) {
      this.slider.value = v;
      this.slider.onChange(v);
    }
  }
}

/* The wiring.  First level: one row per entry (icon + title, the check mark on the index the
 * host's current-level callback names).  Second level: the entry's subTitle on top, then its
 * sub-items.  Bottom: the slider area when the host supplied one.  Everything renders what the
 * model holds — no built-in speed/clarity constants anywhere (the spec's point). */
@Component
export struct MenuPanel {
  model: MenuModel = new MenuModel();
  @State openIndex: number = -1;
  @State current: number = -1;
  @State sliderValue: number = 0;
  /* 4.3: @Prop, not plain — a plain member's value updates on parent re-render but does NOT
   * put the child back on the re-render path, so the visibility attribute below would stay
   * frozen at None (measured on device 2026-12-20: the menu opened in state, the sheet never
   * rendered).  @Prop syncs parent -> child AND re-renders. */
  @Prop @Watch('onVisibleSync') visible: boolean = false;
  /* Task 3.4 (D11): the same split as the control panel — the tracker is the model's, @State
   * mirrors it, the pixels read the layout.  The panel's half of the reflow is its SHAPE: the
   * bottom sheet it has always been on xs/sm, a fixed-width right-side panel from md up (the
   * container positions it — ArkUI parents align children; the panel reports its shape). */
  tracker: BreakpointTracker = new BreakpointTracker();
  private detach: (() => void) | null = null;
  @State layout: LayoutPanel = layoutFor('sm');
  style: UiStyle = resolveUi(uiDefault);

  aboutToAppear() {
    this.openIndex = this.model.openIndex;
    this.current = this.model.currentLevel();
    if (this.model.slider)
      this.sliderValue = this.model.slider.value;
    this.layout = this.tracker.layout;
    this.tracker.onTierChange = (t: BreakpointTier, l: LayoutPanel) => { this.layout = l; };
    const ctx = this.getUIContext().getHostContext();
    if (ctx) {
      attachBreakpoint(ctx, this.tracker).then((d: () => void) => { this.detach = d; });
    }
  }

  aboutToDisappear(): void {
    this.tracker.onTierChange = null;
    if (this.detach) {
      this.detach();
      this.detach = null;
    }
  }

  /* 6.1: a host quick entry's openAt moves the MODEL's openIndex, but this component's openIndex
   * is a @State mirror synced only at aboutToAppear / on click — an external open would render the
   * stale level.  Re-sync on the visibility flip: a normal toggleOpen is already in sync (no-op),
   * an openAt lands on the tab the host asked for. */
  onVisibleSync(): void {
    if (this.visible) {
      this.openIndex = this.model.openIndex;
      this.current = this.model.currentLevel();
    }
  }

  /* player-ui-polish 3.1 (D4): the sheet head's title — the current level's name (the second
   * level's 带顶部标题 lands here), '更多' at the first level / an unselected tab bar. */
  private headTitle(): string {
    const v = this.model.visibleEntries();
    if (this.openIndex >= 0 && this.openIndex < v.length) {
      const e = v[this.openIndex];
      return e.subTitle ?? e.title;
    }
    return '更多';
  }

  /* player-ui-design 3.1 (D-design6): is the first level a tabbed sheet?  The host marks the
   * first-level entries layout='tabs'; the panel then renders them as a persistent tab bar with
   * the selected entry's sub-items beneath (instead of the row list / drill-down). */
  private isTabsFirstLevel(): boolean {
    const v = this.model.visibleEntries();
    return v.length > 0 && v[0].layout === 'tabs';
  }

  /* player-ui-design 3.2 (D-design6): the sub-item presentation per the entry's layout —
   * 'grid' renders an episode-style wrapping grid, 'chips' a horizontal pill row, anything else
   * (incl. the default and 'tabs', whose content is a plain list) renders rows.  The host still
   * supplies the sub-items; layout only says HOW they render. */
  @Builder
  subItemsContent(entry: MenuEntry) {
    if (entry.layout === 'grid') {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(entry.subItems ?? [], (s: MenuSubItem, i: number) => {
          /* player-ui-polish 3.4 (D4): the playing item carries the accent border + the
           * top-right "正在播放" dot (the design's .ep.playing::after). */
          Stack({ alignContent: Alignment.TopEnd }) {
            Column() {
              Text(s.title).fontSize(13)
                .fontColor(this.current === i ? this.style.accentColor : Color.White)
            }
            .width(64).height(40)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(this.current === i ? this.style.activeBg : this.style.chipBg)
            .borderRadius(8)
            .border({ width: 1, color: this.current === i ? this.style.accentColor : Color.Transparent })
            if (this.current === i) {
              Circle().width(6).height(6)
                .fill(this.style.accentColor)
                .margin({ top: 5, right: 5 })
                .hitTestBehavior(HitTestMode.None)
            }
          }
          .width(64).height(40)
          .margin(4)
          .onClick(() => {
            const r = this.model.clickSub(this.openIndex, i);
            this.current = this.model.currentLevel();
            if (r === 'fired')
              this.model.toggleOpen();
          })
        }, (s: MenuSubItem, i: number) => 'g' + i)
      }
      .width('100%').padding({ left: 8, right: 8 })
    } else if (entry.layout === 'chips') {
      Scroll() {
        Row({ space: 8 }) {
          ForEach(entry.subItems ?? [], (s: MenuSubItem, i: number) => {
            Text(s.title)
              .fontSize(13)
              .padding({ left: 14, right: 14, top: 7, bottom: 7 })
              .backgroundColor(this.current === i ? this.style.activeBg : this.style.chipBg)
              .borderRadius(16)
              .onClick(() => {
                const r = this.model.clickSub(this.openIndex, i);
                this.current = this.model.currentLevel();
                if (r === 'fired')
                  this.model.toggleOpen();
              })
          }, (s: MenuSubItem, i: number) => 'c' + i)
        }
      }
      .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
      .width('100%').padding({ left: 8, right: 8 })
    } else {
      ForEach(entry.subItems ?? [], (s: MenuSubItem, i: number) => {
        Row() {
          Text(s.icon).fontSize(16).margin({ right: 8 })
          Text(s.title).fontSize(15).layoutWeight(1)
        }
        .width('100%').padding(12)
        .onClick(() => {
          const r = this.model.clickSub(this.openIndex, i);
          this.current = this.model.currentLevel();
          if (r === 'fired')
            this.model.toggleOpen();
        })
      }, (s: MenuSubItem, i: number) => 's' + i)
    }
  }

  build() {
    Column() {
      /* player-ui-polish 3.1 (D4): the sheet chrome — the grab handle and the head (current
       * level's title + the close button; closing is the same toggleOpen the leaf rows use,
       * so the host's onOpenChange mirror fires and the container unmounts with its exit
       * transition). */
      Row()
        .width(42).height(4).borderRadius(2)
        .backgroundColor('#40FFFFFF')
        .margin({ top: 10, bottom: 10 })
      Row() {
        Text(this.headTitle()).fontSize(15).fontWeight(FontWeight.Bold).fontColor(Color.White)
          .layoutWeight(1)
        Button({ type: ButtonType.Circle }) {
          StyleIcon({ iconKey: 'close', iconSize: 14 })
        }
        .width(28).height(28)
        .backgroundColor('#14FFFFFF')
        .onClick(() => { this.model.toggleOpen(); })
      }
      .width('100%').padding({ left: 6, right: 6, bottom: 10 })

      if (this.isTabsFirstLevel()) {
        /* D-design6: the first level is a persistent horizontal tab bar; the selected entry's
         * sub-items render beneath it.  player-ui-polish 3.1: the tabs are PILLS (the design's
         * .sheet-tab) — accent text on activeBg when selected, subdued otherwise. */
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.model.visibleEntries(), (e: MenuEntry, i: number) => {
              Text(e.title)
                .fontSize(12.5)
                .fontColor(this.openIndex === i ? this.style.accentColor : '#B8FFFFFF')
                .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                .backgroundColor(this.openIndex === i ? this.style.activeBg : this.style.chipBg)
                .borderRadius(16)
                .onClick(() => {
                  this.model.click(i);
                  this.openIndex = this.model.openIndex;
                  this.current = this.model.currentLevel();
                })
            }, (e: MenuEntry, i: number) => 't' + i)
          }
        }
        .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
        .width('100%')
        .padding({ bottom: 12 })

        if (this.openIndex >= 0) {
          /* the selected tab's sub-items, beneath the bar */
          this.subItemsContent(this.model.visibleEntries()[this.openIndex])
        }
      } else if (this.openIndex < 0) {
        ForEach(this.model.visibleEntries(), (e: MenuEntry, i: number) => {
          Row() {
            Text(e.icon).fontSize(16).margin({ right: 8 })
            Text(e.title).fontSize(15).fontColor(Color.White).layoutWeight(1)
            if (this.current === i)
              StyleIcon({ iconKey: 'check', iconSize: 15, iconColor: this.style.accentColor })
          }
          .width('100%').padding(12)
          .onClick(() => {
            const r = this.model.click(i);
            this.openIndex = this.model.openIndex;
            this.current = this.model.currentLevel();
            if (r === 'fired')
              this.model.toggleOpen();   /* 4.3: leaf fires → the sheet folds away */
          })
        }, (e: MenuEntry, i: number) => 'e' + i)
      } else {
        /* The second level — its 带顶部标题 is the sheet head's title now (3.1); the content
         * and the back row remain. */
        this.subItemsContent(this.model.visibleEntries()[this.openIndex])
        Row() {
          StyleIcon({ iconKey: 'iconBack', iconSize: 14, iconColor: '#B8FFFFFF' })
          Text('返回').fontSize(14).fontColor('#B8FFFFFF').margin({ left: 4 })
        }
        .padding(12)
        .onClick(() => {
          this.model.back();
          this.openIndex = this.model.openIndex;
        })
      }

      if (this.model.slider) {
        /* The 滑块图标 (settings-api): '' = the platform thumb, the shipped look; a custom
         * glyph labels the slider row.  The row is the spec's 底部滑杆区 — the icon decorates
         * it, the model's contract (value + range + onChange) is untouched. */
        if (this.style.sliderIcon !== '') {
          Row() {
            Text(this.style.sliderIcon).fontSize(16)
          }
          .width('100%').padding({ left: 4, top: 4 })
        }
        Slider({ value: this.sliderValue, min: this.model.slider.min, max: this.model.slider.max })
          .width('100%')
          .onChange((v: number) => { this.sliderValue = v; this.model.slide(v); })
      }
    }
    .width(this.layout.menuSidePanel ? this.layout.menuWidthVp : '100%')
    .padding({ left: this.layout.hPaddingVp, right: this.layout.hPaddingVp, bottom: 16 })
    .backgroundColor(this.style.panelBg)   /* 5.1 (D-design1): the sheet carries the theme's dark
                                                 * panel background (was a flat '#CC000000') */
    /* player-ui-polish 3.1 (D4): the bottom sheet's top corners are rounded (the design's
     * 22px); the md+ side panel keeps square corners (a right-side card, not a sheet). */
    .borderRadius(this.layout.menuSidePanel ? 0 : { topLeft: 22, topRight: 22 })
    .visibility(this.visible ? Visibility.Visible : Visibility.None)
  }
}
