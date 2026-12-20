# Tasks

Prerequisite (parallel, tracked in `refine-player-ux`'s ledger): its 5.3 (feedback-overlay device
verification) and 6.1 (full-suite regression) close first — this change's tasks assume a green
interaction skeleton. Stacking order: `refine-player-ux` archives BEFORE `player-ui-design`.

## 1. Theme foundation (UiSettings) — D-design1

- [x] 1.1 Add the theme keys — 强调色 (accentColor), 面板背景 (panelBg), 胶囊/标签背景 (chipBg), 选中态
  (activeBg), plus any further skin tokens the design needs — to all four UiSettings switch sites
  (UI_KEYS, uiDefault, setUiDefault, resolveUi) + UiStyle fields + uiDefaults; the DEFAULTS are the
  design稿's values (accent `#3ddc97`, panel `#171a22`, …) so an unwired host ships the design look.
  Verify: extend UiSettings.test to assert all four switch sites per key — isUiKey accepts it, the
  global default resolves to the design value when unset, an instance override wins, resolveUi
  carries the override field-by-field.

## 2. Control panel elements — D-design2/3/4/5

- [x] 2.1 Center play button (D-design2): ControlPanel renders a large centered play/pause button
  while playback is paused (state === Paused), glyph from `iconPlay`/`iconPause`, rendering-only (the
  paused state already flows). Verify: ControlPanel.test asserts the center play renders when paused
  and its tap toggles playback; on-device screenshot shows it over the paused picture.
- [x] 2.2 Quick entries (D-design3): PlayerView gains `quickEntries: QuickEntry[] | null`
  (host-supplied, mirroring `menuEntries`); ControlPanel renders them in the bottom row, each firing
  its action. Verify: the demo supplies 倍速/字幕/选集/下一集 entries that render and fire on device;
  a quick entry whose action opens the menu rides MenuModel's openAt (added in 3.1 if needed).
- [x] 2.3 Cast entry (D-design4): `PlayerViewCallbacks` gains `onCast?: () => void`; the panel header
  renders the cast button firing it (button + callback only — the mechanism is the host's). Verify:
  on device, tapping cast fires the host callback (the demo logs/toasts it).
- [x] 2.4 Rail lock (D-design5): the lock button moves from the panel header to a side rail (rendered
  when `isFullscreen`); locking HIDES the overlay and shows a centered unlock pill (the one live
  control, normal HitTestMode); unlocking restores. `PanelModel.setLocked` hides (not just cancels the
  pending hide). Verify: PanelModel.test covers locked → overlay hidden → unlock restores; on device,
  the rail renders in fullscreen, lock hides + the unlock pill shows, unlock restores normal tapping.

## 3. Menu presentation — D-design6

- [x] 3.1 Layout metadata + tabs first level (D-design6): `MenuEntry` gains
  `layout?: 'tabs'|'chips'|'grid'|'rows'` (default `rows` = today's look). A first level with
  `layout='tabs'` renders as a persistent horizontal tab bar with the selected entry's sub-items
  beneath (the design's tabbed sheet); the drill-down fallback (tabs = first level, entering hides
  them) ships if ArkUI fights the simultaneous layout. `MenuModel` may grow `openAt(tabIndex)` for
  2.2's quick entries. Verify: MenuPanel.test — a tabs first level renders the tab bar + content
  beneath (or drill-down, recorded); on-device decides persistent-vs-drill-down and records it here.
- [ ] 3.2 Sub-item presentation: sub-items render as chips (pill row) or grid (episode-grid style) per
  their `layout`. Verify: MenuPanel.test — chips and grid render from host-supplied sub-items; the
  demo's 选集 entry supplies a grid of episodes, 倍速/清晰度/字幕 supply chips.

## 4. Feedback shapes — D-design7

- [ ] 4.1 Zone flash: a zone double-tap (left/right) flashes a radial hint on that side ("⏪ 10 秒" /
  "⏩ 10 秒") — today the zone seek fires `verbs.seekTo` and sets NO feedback. `GestureModel.doubleTap`
  gains zone feedback; the component renders the zone flash (HitTestMode.None). Verify:
  GestureLayer.test — a zone double-tap produces the zone feedback string; on device the flash shows.
- [ ] 4.2 Speed flag: a top pill ("2.0x 快进中") shows while the long-press boost is held, fades on
  release. The model already tracks `speedBoosted`; the component renders the flag. Verify:
  GestureLayer.test — a long press shows the speed flag; on device it shows over the picture.
- [ ] 4.3 Toast (auto-fade): transient confirmations (锁定/倍速切换/清晰度切换) render as auto-fading
  toasts, replacing the sticky centered label FOR confirmations (gesture feedback like
  volume/brightness keeps tracking the finger). New behavior: the toast auto-fades after ~1 s.
  Verify: GestureLayer.test — a confirmation toast appears and auto-fades without a following
  gesture; on device it fades.

## 5. Theme application

- [ ] 5.1 Thread the theme through components (D-design1): ControlPanel/MenuPanel/GestureLayer read
  `accentColor`/`panelBg`/`chipBg`/`activeBg` from the resolved style and render with them — accent on
  the knob/played bar/active states, panel bg on the sheet, chip bg on tabs/chips. Verify: the build
  compiles clean; an on-device screenshot shows the design look (green accent, dark panel, rounded
  chips) replacing the old white/default rendering.

## 6. Integration

- [ ] 6.1 Demo integration: Index.ets wires the design's look + quick entries (倍速/字幕/选集/下一集) +
  cast entry + 选集 grid as the tester-facing proof (same pattern as refine 4.5's aspect entry).
  Verify: build the demo HAP; on device the panel shows the design look, quick entries render and open
  the sheet at the right tab, cast fires, the 选集 grid renders.
- [ ] 6.2 Full-suite regression: `./scripts/build.ps1 test`, then run the full cyplayer@ohosTest
  suite — the existing panel/gesture/menu/settings/injection classes stay green alongside the new
  ones. Verify: the suite is green; record any device-vs-emulator branch facts encountered.

## Workflow follow-up

- Prerequisite: `refine-player-ux` 5.3 + 6.1 close first (parallel); this change assumes a green
  skeleton.
- Ledger convention: one commit per task, flipping the checkbox as each lands (CLAUDE.md).
- Archive AFTER `refine-player-ux` archives (stacking order: refine first, then player-ui-design —
  the cumulative deltas for 控制面板/可定制项 assume refine's text is already in the main spec).
- Device-verification pass for the device-pending clauses: 3.1's persistent-tabs-vs-drill-down, 2.4's
  rail lock, 5.1's theme look, and gesture feel (zone flash, speed flag, toast timing).