# Proposal

## Why

The interaction and surface layer landed functionally (3.x) but reads as scaffolding
beside mainstream players like VLC: the progress bar is display-only (no drag, no knob,
no time text), seeking is a swipe with no feedback beyond the old live-seek shape,
double-tap is an unstructured play/pause toggle, the "more" button in the panel is a
dead end (MenuPanel exists but nothing wires it), the lock button never appears
(PlayerView hardcodes `isFullscreen: false`), and the panel auto-hides even while the
picture is paused. The user asked for a refined UI ("要精致的UI") modelled on mainstream
players — and the pieces are already in this repo (MenuPanel, GestureModel, UiSettings);
what is missing is the wiring, the seek interaction shape, and the polish.

## What Changes

- **Seek/scrub**: the progress bar becomes draggable — rounded thicker track with a knob,
  human-readable time labels on both ends, a live preview bubble (human time) while
  dragging, and **commit on release** (no live-seek storm on kernel B: each seek is a
  flush+reseek, so dragging must not fire one per frame).
- **Gesture vocabulary**: double-tap becomes zone-aware — left 1/3 = −10 s, right 1/3 =
  +10 s, center keeps play/pause (all existing verbs preserved; single tap still toggles
  the panel); long-press = 2× speed while held, restore 1× on release (MX form, value is a
  settings key); side-positioned vertical overlays for volume (right, 🔊) and brightness
  (left, ☀) replace whatever feedback shape exists today; volume sensitivity denominator
  becomes height instead of width/2 (fixes cross-device feel).
- **Panel & entries**: fullscreen state becomes real — PlayerView stops hardcoding
  `isFullscreen: false`, the lock button appears in fullscreen and works; the panel's
  "more" button wires to a MenuModel the component owns (aspect-ratio entry: per-instance
  renderMode path through PlayerCore); panel stays visible while playback is paused
  (no auto-hide during pause — the one spec scenario amendment).
- **Visual polish**: gradient scrim (top/bottom dark → middle transparent) replaces the
  flat `#99000000`; show/hide animation for the panel; layout/motion refinement of the
  feedback overlay family. Icons keep the string-glyph mechanism (UiSettings keys stay
  host-customizable — SymbolGlyph would break the customization contract).

Non-goals: no kernel hot-path work; no new kernel verbs beyond the per-instance
renderMode path; live-seek-during-drag stays a later tunable, not this change's shape.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `ui-layer`: gesture control gains zone double-tap (−10 s / +10 s / play-pause),
  long-press speed, and the seek scenario changes from live-seek to preview-during-drag +
  commit-on-release; the control panel gains draggable progress with knob and time labels,
  a real fullscreen/lock path, a wired more-menu entry, and the auto-hide scenario gains
  "不暂停于暂停期间自动隐藏" (panel sticky while paused); feedback overlays take a defined
  side-positioned shape.
- `settings-api`: 可定制项 gains the new interaction keys this change introduces —
  long-press speed value (default 2×), double-tap seek step (default 10 s), and the
  pause-sticky switch — all host-tunable through the existing per-instance/global-default
  mechanism.

## Impact

- `cyplayer/src/main/ets/ControlPanel.ets`: PanelModel gains a playback-state input
  (pause-sticky), the progress bar becomes a drag target with knob + time text, scrim
  becomes a gradient, lock button becomes reachable.
- `cyplayer/src/main/ets/GestureLayer.ets`: zone double-tap, long-press speed gesture,
  seek preview callback, volume denominator fix.
- `cyplayer/src/main/ets/PlayerView.ets`: wire the dead `onMore`, fullscreen-state
  propagation into ControlPanel, seek preview/commit shape, MenuModel ownership.
- `cyplayer/src/main/ets/PlayerCore.ets`: per-instance renderMode path (nativeOwner-only
  gate gains an overrides branch — small; PlaybackMachine overrides already carry the
  field).
- `cyplayer/src/main/ets/UiSettings.ets`: new style/setting keys (long-press speed,
  seek step, pause-sticky, feedback overlay shapes if needed).
- `entry/src/main/ets/pages/Index.ets`: demo gains the aspect-ratio entry and menu
  usage (tester-facing proof).
- Tests: ControlPanel.test / GestureLayer.test extensions + new classes for the seek
  preview and pause-sticky logic.