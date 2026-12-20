# Proposal

## Why

The interaction skeleton landed (`refine-player-ux`, 15/17) but the SURFACE reads as scaffolding
beside the target design (移动端播放器UI.html): white glyphs on a flat dark panel, the lock buried
in the panel header, every option (speed/quality/subtitle/episode) behind a single ⋯ menu rendered
as plain vertical rows, no paused-state affordance, no cast entry, and feedback that sticks instead
of fading. The design稿 is the productized target for the SAME UX direction refine-player-ux built
— this change lands its visual language and the new interaction shapes it introduces, on top of
that skeleton.

## What Changes

- **Theme becomes the shipped look**: new theme keys (accent color, panel background, chip/tab
  background, active states) join UiSettings' four switch sites; the DEFAULTS are the design稿's
  values (accent `#3ddc97`, dark panel `#171a22`, rounded chips) — hosts override per-instance/global
  as usual (the "defaults ARE the shipped look" contract, now pointing at the design).
- **Center play button**: the panel gains a large center play/pause button shown while paused (the
  design's paused-state affordance).
- **Quick entries**: the panel's bottom row gains host-configured quick-entry buttons (design:
  倍速/字幕/选集/下一集) — the host supplies the entry list (same pattern as `menuEntries`), the
  panel renders it.
- **Cast entry**: the panel header gains a cast button + host callback. Button + callback ONLY —
  the cast MECHANISM is the host's/kernel's (feasibility-first: kernel A hosts wire system cast,
  kernel B hosts defer). No cast implementation in this change.
- **Lock rail**: the lock moves from the panel header to a side rail; locking hides the whole
  overlay and shows a center unlock pill (the design's pocket-proof shape) instead of keeping the
  panel visible with the unlock buried in the header.
- **Menu presentation vocabulary**: MenuPanel entries gain a `layout` metadata
  (`tabs`/`chips`/`grid`/`rows`); the panel renders the first level as horizontal tabs and sub-items
  as chips or a grid per metadata. The data-driven contract is preserved (host still supplies
  entries; episodes/quality/subtitles stay host concepts, the grid is just a presentation).
- **Feedback shapes**: zone double-tap flashes a zone hint (⏪/⏩ + step), long-press shows a top
  speed flag, transient confirmations become auto-fading toasts (replacing the sticky centered
  label for confirmations).

Non-goals: no kernel hot-path work; no cast mechanism (button + callback only); no episode concept
built into the HAR (episodes are host-supplied entries); no icon technology change (string glyphs
stay host-customizable).

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `ui-layer`: 控制面板 gains center play, quick entries, cast entry, and the rail lock; 锁屏 changes
  from in-header to rail + hide-all + center unlock; 更多设置面板（数据驱动） gains presentation
  metadata (tabs/chips/grid/rows); 加载与提示 gains toast (auto-fade), zone-flash, and speed-flag
  feedback shapes.
- `settings-api`: 可定制项 gains the theme keys (accent/panel/chip colors + active states) and the
  quick-entry/cast configuration the design introduces.

## Impact

- `cyplayer/src/main/ets/UiSettings.ets`: theme keys join the four switch sites (UI_KEYS, uiDefault,
  setUiDefault, resolveUi) + UiStyle fields + uiDefaults (defaults = design values).
- `cyplayer/src/main/ets/ControlPanel.ets`: center play, quick entries, cast button, rail lock (lock
  moves out of the header), theme rendering.
- `cyplayer/src/main/ets/MenuPanel.ets`: presentation metadata rendering (tabs/chips/grid/rows).
- `cyplayer/src/main/ets/GestureLayer.ets`: zone-flash, speed-flag, toast feedback shapes.
- `cyplayer/src/main/ets/PlayerView.ets`: quick-entry/cast wiring, rail lock behavior, theme
  propagation to components.
- `entry/src/main/ets/pages/Index.ets`: demo wires the design's look + quick entries + cast entry.
- Tests: UiSettings.test (theme keys, four switch sites), ControlPanel.test (center play/quick
  entries/rail lock), MenuPanel.test (presentation metadata), GestureLayer.test (feedback shapes).

**Prerequisite / sequencing**: `refine-player-ux`'s 5.3 (feedback-overlay device verification) and
6.1 (full-suite regression) close first — this change builds on the interaction skeleton those
verify. They run in parallel; this change's tasks assume a green skeleton.