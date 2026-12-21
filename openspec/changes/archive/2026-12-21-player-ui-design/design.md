# Design

## Context

See proposal.md — Why. The constraints that shape this design are the ones the code already states:

- **The stack.** `refine-player-ux` (15/17) built the interaction skeleton and will archive FIRST.
  Its deltas MODIFY 控制面板 / 手势控制 / 可定制项. This change stacks on top: its deltas for 控制面板
  and 可定制项 are written CUMULATIVELY (refine's text + this change's additions), so archive order
  refine → player-ui-design loses nothing. 锁屏 / 更多设置面板 / 加载与提示 are untouched by refine,
  so their deltas start from the current main spec.
- **UiSettings is a four-switch-site string-key contract.** refine-player-ux 1.1 grew three
  interaction keys the same way (UI_KEYS, uiDefault, setUiDefault, resolveUi + UiStyle + uiDefaults).
  Theme keys join that mechanism; nothing new is needed to consume them.
- **PanelModel / MenuModel / GestureModel are pure and testable.** The show/hide/timer, menu
  navigation, and gesture logic live in the models (ohosTest drives them); the @Components are thin
  rendering. New behavior lands model-first where it is logic (lock behavior), rendering-only where
  it is look (center play, theme).
- **D11 fullscreen** is real (refine 4.2): `isFullscreen` flows into the panel, the lock button
  renders. This change MOVES the lock (header → rail) and changes lock BEHAVIOR (keep-panel →
  hide-all + center unlock).
- **MenuModel/MenuPanel exist and are wired** (refine 4.3/4.5): the more button opens a host-supplied
  entry list. This change adds PRESENTATION vocabulary to it (tabs/chips/grid), not new structure.
- **The settings-api already names a 联播回调** (next/previous episode path) and a 清晰度选择回调 —
  the design's 下一集 button and 清晰度 tab ride those; no new callback mechanism.

## Goals / Non-Goals

**Goals:**
- The design稿's LOOK becomes the shipped default (theme keys, defaults = design values).
- The design's new interaction shapes land: center play (paused), quick entries, cast entry, rail
  lock (hide-all), tabbed option sheet (presentation metadata), feedback shapes (zone-flash,
  speed-flag, toast).
- Everything stays data-driven where the project is data-driven (entries, colors, icons are
  host-customizable; the panel renders what it is given).

**Non-Goals:**
- No cast MECHANISM (button + callback only; the host/kernel implements casting).
- No episode/playlist concept in the HAR (episodes are host-supplied entries; the grid is a
  presentation of them).
- No new gesture verbs (the design reuses refine's zone double-tap / long-press / vertical drag).
- No icon technology change (string glyphs stay).
- No kernel hot-path work.

## Decisions

### D-design1: Theme keys join the four switch sites; the defaults ARE the design

`accentColor`, `panelBg`, `chipBg`, `activeBg` (and any further skin tokens the design needs) join
UiSettings' four switch sites + UiStyle fields + uiDefaults. The DEFAULTS are the design稿's values
(accent `#3ddc97`, panel `#171a22`, …) — so an unwired host ships the design look, and a host
overrides per-instance/global through the existing mechanism. This is the "defaults ARE the shipped
look" contract pointed at the design. **Alternative:** a separate Theme interface passed to
components — rejected: the string-key contract is established and hosts already override via
`setSetting`; a parallel theme channel would fork the customization story.

### D-design2: Center play is a rendering-only addition to ControlPanel

The panel already receives `state: number` (PlayerState) and the model already tracks playing
(`setPlaying`). The center play button renders when playback is paused (state === Paused) — a large
circular button centered in the overlay, its glyph from `iconPlay`/`iconPause`. No new model logic,
no new state: the paused state already flows. **Alternative:** a dedicated CenterPlay model —
rejected: the state already exists; a model would duplicate it.

### D-design3: Quick entries are a PlayerView prop (host-supplied), mirroring menuEntries

`quickEntries: QuickEntry[] | null` on PlayerView (plain field, set once, like `menuEntries`/
`sourceOptions`). Each `QuickEntry` = `{ title, icon, action? }`. ControlPanel renders them in the
bottom row; the design's 倍速/字幕/选集/下一集 are the demo's host-supplied instances. A common
action is "open the menu at a tab" (see D-design6), so MenuModel may grow an `openAt(tabIndex)`
helper — but the wiring stays the host's choice. **Alternative:** settings keys — rejected: a quick
entry is a list of {title, icon, action} (complex objects with closures), not simple values; a prop
matches `menuEntries` exactly.

### D-design4: Cast = a button + a host callback; the mechanism is the host's

`PlayerViewCallbacks` gains `onCast?: () => void`. The panel header renders the cast button (design
top bar). The cast MECHANISM is out of scope: kernel-A hosts wire the system cast path, kernel-B
hosts defer. Feasibility-first — the design shows a BUTTON, and a button + callback is the honest
contract. **Alternative:** implement casting in the HAR — rejected: it is a kernel/framework concern
(AVSession/castDetector for kernel A, a stream server for kernel B), and the design only asks for the
entry.

### D-design5: Rail lock — the lock moves to a side rail and locking HIDES everything

The lock button leaves the panel header and rides a side rail (rendered when `isFullscreen`, the
spec scopes 锁定 to fullscreen). Locking now: (a) cancels any pending hide (PanelModel.setLocked
already does), (b) HIDES the overlay, (c) shows a centered unlock pill (the only live control).
Unlocking restores. This is a BEHAVIOR change to the lock (refine kept the panel visible with the
unlock buried in the header); the design's pocket-proof shape is the target. The unlock pill is a new
centered element, `HitTestMode` normal (it MUST receive the unlock tap — the one overlay that does).
**Alternative:** keep the panel visible when locked — rejected: the design's rail + hide-all is the
point, and it is more pocket-proof.

### D-design6: MenuPanel gains a `layout` presentation metadata; tabs render first level + content

`MenuEntry` gains `layout?: 'tabs' | 'chips' | 'grid' | 'rows'` (default `rows` = today's look). When
the FIRST level is `tabs`, the panel renders the entries as a persistent horizontal tab bar with the
selected entry's sub-items rendered BENEATH it (the design's tabbed sheet: tabs always visible,
content below). Sub-items render as `chips` (pill row), `grid` (episode-grid style), or `rows`
(today). The data-driven contract is untouched — the host still supplies entries; `layout` only says
HOW to render them. **Alternative considered:** persistent tabs vs drill-down (tabs hidden once you
enter a sub-level) — the design shows persistent tabs; if ArkUI fights the simultaneous tabs+content
layout on device, the fallback is drill-down (tabs are the first level, entering hides them), which
still delivers the vocabulary with less layout risk. Recorded as a Risk, decided on device.

### D-design7: Feedback shapes — zone-flash, speed-flag, toast

GestureLayer's feedback rendering (refine 5.3's side bars + seek pill) gains three more shapes:
(a) ZONE-FLASH — a zone double-tap (left/right) flashes a radial hint on that side ("⏪ 10 秒" /
"⏩ 10 秒"), which today has NO visual (the zone seek fires `verbs.seekTo` and sets no feedback);
(b) SPEED-FLAG — a top pill ("2.0x 快进中") while the long-press boost is held; (c) TOAST — an
auto-fading confirmation ("已锁定" / "倍速 2x"), replacing the sticky centered label FOR
CONFIRMATIONS (the sticky label stays for gesture feedback like volume/brightness). The model keeps
producing its strings; the component picks the shape. Toast auto-fade is the one NEW behavior (the
current feedback sticks until the next gesture). **Alternative:** keep one sticky label for
everything — rejected: the design distinguishes transient confirmations (fade) from gesture feedback
(track the finger).

## Risks / Trade-offs

- **[Theme default changes the shipped look]** → it IS the point (a UI-optimization change), but any
  test asserting the old default look must be re-checked. UiSettings.test asserts the MECHANISM
  (four switch sites), not exact color values — verify no test hard-codes `#FFFFFF` as a default.
- **[MenuPanel tabs+content simultaneous layout]** → ArkUI may fight a persistent tab bar + content
  below in a bottom sheet. Fallback: drill-down (tabs = first level, entering hides them). Decided on
  device; the vocabulary (tabs/chips/grid) is unchanged either way.
- **[Rail lock behavior change strands the unlock]** → locking hides the overlay; if the unlock pill
  fails to render or time-outs away, the lock is stranded. Mitigation: the unlock pill is the one
  overlay with normal HitTestMode and PanelModel.setLocked already cancels the pending hide; test
  locked → hidden → unlock restores.
- **[Header crowding]** → the header now carries back/title/more/screenshot/cast (+ lock moved to
  rail). On narrow screens this can overflow. The ui-layer 响应式布局 requirement governs; the
  breakpoint layout (`layout.buttonSizeVp`/`gapVp`) absorbs it, verify no truncation on a phone.
- **[Quick-entry → menu-tab wiring]** → a host whose quick entry opens the menu at a tab needs
  MenuModel to answer "open at tab X." If `openAt` is added, the test covers it; if the host wires it
  manually (toggleOpen after setting a tab), no model change. Implementation decides.
- **[Stacking archive order]** → player-ui-design archives AFTER refine-player-ux. If it archives
  first, refine's 控制面板/可定制项 deltas would need reconciling. The proposal notes the order; the
  cumulative deltas assume refine-first.

## Migration Plan

Additive; no data migration. The theme default changes the LOOK (that is the change's purpose);
rollback = revert the commits, no state to clean. The demo's Index.ets gains the design's look +
quick entries + cast entry as the tester-facing proof (same pattern as refine 4.5's aspect entry).

## Open Questions

- Whether the MenuPanel tabs stay persistent during drill-in (design shape) or fall back to
  drill-down (tabs = first level) — a device-feel answer, does not change the specs or the task
  breakdown (the vocabulary is the same either way).
- Whether quick entries should ALSO be setSetting-able per instance (a host wanting per-instance
  quick entries) — the prop covers the common case; a per-instance variant can join later without
  changing anything here.