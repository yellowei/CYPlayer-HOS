/*
 * Task 3.3's tests — the ui-layer spec's 更多设置面板 scenarios, run against MenuModel (the
 * pure logic; MenuPanel.ets states why the logic lives one floor below the pixels).
 *
 *   宿主自定义菜单项 — two custom entries (each with an action), one with sub-items → two
 *     first-level items, click enters the second level, actions fire individually.  The model
 *     renders what it is GIVEN — that is the whole requirement, and the test asserts exactly
 *     that structure.
 *   面板选择清晰度 — the selection goes through the host's callback (settings-api's
 *     清晰度选择回调: the current-level callback answers which index is current) and fires
 *     immediately — 即时生效 is the action firing synchronously.  The position continuity the
 *     scenario's THEN half asks for is the SWITCH's contract, not the panel's — ClaritySwitch
 *     .test.ets owns it against the pipeline.
 *   Plus the bottom slider area (the spec's 底部滑杆区 — generic on purpose, the host wires it).
 */
import { describe, it, expect } from '@ohos/hypium';
import { MenuModel } from '../../../../Index';
import { MenuEntry, MenuSubItem, MenuSlider } from '../../../../Index';

export default function menuPanelTest() {
  describe('MenuPanel', () => {
    it('host_custom_entries_render_as_passed_and_actions_fire', 0, () => {
      const fired: string[] = [];
      const sub: MenuSubItem[] = [
        { title: 'Level A', icon: 'a', action: () => { fired.push('A'); } },
        { title: 'Level B', icon: 'b', action: () => { fired.push('B'); } },
      ];
      const entries: MenuEntry[] = [
        { title: 'Screenshot', icon: 's', action: () => { fired.push('shot'); } },
        { title: 'Clarity', icon: 'c', subItems: sub, subTitle: 'Choose clarity' },
      ];
      const m = new MenuModel();
      m.setEntries(entries);
      expect(m.entries.length).assertEqual(2);              /* 一级两项，按传入结构 */
      expect(m.click(0)).assertEqual('fired');              /* a leaf fires its own action */
      expect(fired.join(',')).assertEqual('shot');
      expect(m.click(1)).assertEqual('entered');            /* the entry with sub-items ENTERS */
      expect(m.openIndex).assertEqual(1);
      m.clickSub(1, 1);                                     /* 动作各自触发 */
      expect(fired.join(',')).assertEqual('shot,B');
    })

    it('clarity_selection_fires_the_host_callback_immediately', 0, () => {
      const fired: string[] = [];
      let current = 0;
      const m = new MenuModel();
      m.setCurrentCallback(() => current);                  /* settings-api: the host answers
                                                               which index is current */
      const entries: MenuEntry[] = [
        { title: 'Clarity', icon: 'c', subTitle: 'Choose clarity', subItems: [
          { title: 'Low', icon: 'l', action: () => { current = 0; fired.push('low'); } },
          { title: 'High', icon: 'h', action: () => { current = 1; fired.push('high'); } },
        ] },
      ];
      m.setEntries(entries);
      expect(m.currentLevel()).assertEqual(0);
      m.click(0);
      m.clickSub(0, 1);                                     /* select another clarity level */
      expect(fired.join(',')).assertEqual('high');          /* 即时生效 — fired synchronously */
      expect(m.currentLevel()).assertEqual(1);              /* the host's answer moved with it */
    })

    /* refine-player-ux 4.3 — the dead onMore is wired: PlayerView owns a MenuModel and the
     * panel's more button opens it.  The wiring's model-level shape (the component mirrors it):
     * toggleOpen flips the model's open state and fires onOpenChange (the host's @State render
     * mirror); a leaf's action folding the sheet away (即时生效 then 收起) is the same
     * toggleOpen call from the row's onClick. */
    it('more_opens_the_model_and_host_entries_render', 0, () => {
      const entries: MenuEntry[] = [
        { title: '回到开头', icon: '⏮', action: () => {} },
        { title: '倍速', icon: '▶', subTitle: '播放倍速', subItems: [
          { title: '1×', icon: '', action: () => {} },
        ] },
      ];
      const m = new MenuModel();
      let mirrored: boolean = false;
      m.onOpenChange = (o: boolean) => { mirrored = o; };
      m.setEntries(entries);
      /* Tap more — the same call PlayerView's onMore makes. */
      m.toggleOpen();
      expect(m.open).assertTrue();                 /* 点击更多 → the model opens */
      expect(mirrored).assertTrue();               /* the host's render mirror fired */
      /* The entries RENDER FROM HOST-SUPPLIED DATA — the model renders what it is GIVEN. */
      const vis = m.visibleEntries();
      expect(vis.length).assertEqual(2);
      expect(vis[0].title).assertEqual('回到开头');
      expect(vis[1].title).assertEqual('倍速');
      /* A leaf's action fires AND folds the sheet away (the row's onClick calls toggleOpen). */
      expect(m.click(0)).assertEqual('fired');
      m.toggleOpen();                              /* fold-away */
      expect(m.open).assertFalse();
      expect(mirrored).assertFalse();
      /* Tap more again — reopens; second level: a sub-item fires and returns 'fired'. */
      m.toggleOpen();
      expect(m.open).assertTrue();
      m.click(1);                                  /* enter the sub-items */
      expect(m.clickSub(1, 0)).assertEqual('fired');
    })

    it('the_slider_area_fires_the_host_on_change', 0, () => {
      const fired: number[] = [];
      const m = new MenuModel();
      const s: MenuSlider = { min: 0, max: 100, value: 50, onChange: (v: number) => { fired.push(v); } };
      m.setSlider(s);
      m.slide(80);
      expect(fired.join(',')).assertEqual('80');
      expect(m.slider ? m.slider.value : -1).assertEqual(80);
    })

    /* player-ui-design 3.1 (D-design6) — the tabs first level: the host marks the first-level
     * entries layout='tabs', and MenuModel.openAt(tabIndex) opens the sheet AT a tab (2.2's
     * quick entries use it — a 倍速 quick entry opens the menu with the 倍速 tab selected).
     * The model's half: openAt selects the tab (openIndex) and opens; the selected entry's
     * sub-items are the content beneath.  The component's half (tab bar + content beneath) is
     * verified by hand in the demo; on-device decides persistent-vs-drill-down (tasks.md). */
    it('a_tabs_first_level_opens_at_a_tab_with_its_content_beneath', 0, () => {
      const m = new MenuModel();
      const entries: MenuEntry[] = [
        { title: '倍速', icon: '⏩', layout: 'tabs', subItems: [
          { title: '0.5×', icon: '', action: () => {} },
          { title: '1.0×', icon: '', action: () => {} },
        ] },
        { title: '选集', icon: '📺', layout: 'tabs', subItems: [
          { title: '第 1 集', icon: '', action: () => {} },
        ] },
      ];
      m.setEntries(entries);
      expect(m.openIndex).assertEqual(-1);                 /* first level, nothing selected yet */
      m.openAt(0);                                         /* the quick entry opens at the 倍速 tab */
      expect(m.open).assertTrue();
      expect(m.openIndex).assertEqual(0);                  /* the tab is selected */
      const sel = m.visibleEntries()[m.openIndex];         /* the content beneath = the tab's sub-items */
      expect(sel.title).assertEqual('倍速');
      expect(sel.subItems ? sel.subItems.length : 0).assertEqual(2);
      m.openAt(1);                                         /* switching tabs re-selects */
      expect(m.openIndex).assertEqual(1);
      expect(m.visibleEntries()[m.openIndex].title).assertEqual('选集');
    })

    /* player-ui-design 3.2 (D-design6) — the sub-item presentation: the host supplies sub-items
     * and marks the entry layout='chips' (倍速/清晰度/字幕) or 'grid' (选集); the model stores
     * what it is GIVEN and the component renders the pills / episode grid from them (verified by
     * hand in the demo).  The model's half: the layout is stored per entry and the sub-items stay
     * reachable for rendering. */
    it('chips_and_grid_sub_items_render_from_host_supplied_data', 0, () => {
      const m = new MenuModel();
      const entries: MenuEntry[] = [
        { title: '倍速', icon: '⏩', layout: 'chips', subItems: [
          { title: '0.5×', icon: '', action: () => {} },
          { title: '1.0×', icon: '', action: () => {} },
          { title: '2.0×', icon: '', action: () => {} },
        ] },
        { title: '选集', icon: '📺', layout: 'grid', subItems: [
          { title: '第 1 集', icon: '', action: () => {} },
          { title: '第 2 集', icon: '', action: () => {} },
        ] },
      ];
      m.setEntries(entries);
      expect(m.entries[0].layout).assertEqual('chips');          /* the host's presentation choice */
      expect(m.entries[1].layout).assertEqual('grid');
      expect(m.entries[0].subItems ? m.entries[0].subItems.length : 0).assertEqual(3);
      expect(m.entries[1].subItems ? m.entries[1].subItems.length : 0).assertEqual(2);
      /* entering an entry exposes its sub-items for rendering (the chips / grid's content) */
      m.openAt(1);
      const sel = m.visibleEntries()[m.openIndex];
      expect(sel.layout).assertEqual('grid');
      expect(sel.subItems ? sel.subItems.length : 0).assertEqual(2);
    })

    /* player-ui-polish 3.1 (D4) — the head close button's path: it is the SAME toggleOpen the
     * leaf rows use, so the host's onOpenChange mirror fires false and the container unmounts
     * (the exit transition).  The mask tap rides the identical call. */
    it('the_head_close_and_mask_tap_fold_the_sheet_via_toggle_open', 0, () => {
      const m = new MenuModel();
      const mirror: boolean[] = [];
      m.onOpenChange = (o: boolean) => { mirror.push(o); };
      m.setEntries([{ title: 'x', icon: '', action: () => {} }]);
      m.toggleOpen();                            /* open */
      expect(m.open).assertTrue();
      m.toggleOpen();                            /* the head close button's onClick */
      expect(m.open).assertFalse();
      m.toggleOpen();                            /* reopen */
      m.toggleOpen();                            /* the mask's onClick */
      expect(m.open).assertFalse();
      expect(mirror.join(',')).assertEqual('true,false,true,false');
    })

    /* player-ui-polish 3.4 (D4) — the grid's playing badge predicate: the item the host's
     * current-level callback names carries the accent state + the dot; the rest stay plain.
     * The pixels are the demo's by-hand surface; this pins the predicate the grid renders. */
    it('the_grid_badge_follows_the_hosts_current_level', 0, () => {
      let current = 1;
      const m = new MenuModel();
      m.setCurrentCallback(() => current);
      m.setEntries([{ title: '选集', icon: '', layout: 'grid', subItems: [
        { title: '第 1 集', icon: '', action: () => {} },
        { title: '第 2 集', icon: '', action: () => {} },
      ] }]);
      const badge = (i: number): boolean => m.currentLevel() === i;
      expect(badge(0)).assertFalse();
      expect(badge(1)).assertTrue();             /* the playing item carries the dot */
      current = 0;                               /* the host's answer moves */
      expect(badge(0)).assertTrue();
      expect(badge(1)).assertFalse();
    })
  })
}
