# Design

## Context

The interaction layer landed functionally (3.x) and reads as scaffolding beside VLC-class
players — see proposal.md's Why. The constraints that shape this design are the ones the code
already states:

- **The seek storm.** Every seek on kernel B is a flush+reseek. The old live-seek shape fired
  one per gesture event; dragging a progress bar would fire one per frame. The interaction shape
  must not multiply seeks.
- **UiSettings is a string-key contract.** Hosts customize icons/text/colors through
  `setSetting(key, value)`; `resolveUi` reads override-or-global per key. A new interaction
  key joins that mechanism; nothing new may be needed to consume it.
- **PanelModel is pure and testable.** Show/hide/timer logic has no ArkUI import today; the
  pause-sticky rule must land the same way (a playback-state input, not a timer rewrite).
- **ArkTS strict mode.** No structural typing across the bridge (field-by-field copies), the
  `linearGradient` colors tuple literal is a typing argument (that is why the scrim is a solid
  `#99000000` today), and `getUIContext().getHostContext()` is the route to a window.
- **D11 fullscreen** already exists as `ControlPanel.fullscreen()` (window-orientation API,
  in-library); what is broken is that `PlayerView` hardcodes `isFullscreen: false`, so the lock
  button never renders and the lock's panel-suppression never engages.
- **MenuModel/MenuPanel exist** (3.3, tested) but nothing consumes them: `onMore` in
  PlayerView.ets is an empty comment, and the demo has no menu wiring.

## Goals / Non-Goals

**Goals:**
- The seek interaction becomes mainstream-shaped: preview during drag, commit on release,
  human-readable time everywhere a position is shown.
- The gesture vocabulary becomes zone-aware and long-press-aware without losing any existing
  verb (double-tap center still toggles play/pause; single tap still toggles the panel).
- The dead ends become live: onMore → MenuPanel, `isFullscreen` → real state, lock button
  reachable, panel sticky while paused.
- Visual refinement through layout/motion/scrim, keeping every existing customization
  mechanism intact.

**Non-Goals:**
- No kernel hot-path work; no new kernel verbs beyond the per-instance renderMode path.
- No live-seek-during-drag (stays a later tunable; the commit-on-release shape ships first).
- No icon technology change (SymbolGlyph/skinning) — glyphs stay host-customizable strings.
- No subtitle styling keys, no new gesture beyond the three named (zones reuse double-tap).

## Decisions

### D-ux1: Gradient scrim, not blur, not flat

Replace the solid `#99000000` with a vertical `linearGradient` (top/bottom dark → middle
transparent). Blur (`backgroundEffect`/`blur`) recomputes per frame over moving video — a GPU
cost paid continuously for a static effect; a gradient is free and cinematic, and it keeps the
controls legible without hiding the picture's center. The tuple-literal typing argument that
blocked the gradient in the old comment is resolved by naming the colors array's type at the
call site (ArkTS strict mode requires the argument's type; `LinearGradient` colors accept
`ResourceColor[]` — supply a typed local, not an inline literal, to satisfy arkts typing).

**Alternative considered:** `backgroundEffect(BackgroundStyleType.FORGROUND)` — rejected:
per-frame recompute over video, and it dims uniformly instead of framing the controls.

### D-ux2: Keep the string-glyph icon mechanism

UiSettings keys are strings a host can override. SymbolGlyph would break the customization
contract (a host setting `iconPlay: '▶'` has no way to express a SymbolGlyph config) and gambles
on an API level. Refinement comes from layout, spacing, motion, and the gradient scrim — not
from swapping the icon technology. The screenshot button's hardcoded `'◉'` and the fullscreen
button's hardcoded `Text('⛶')` stay as-is unless a style key already exists for them (it does
for fullscreen: `iconFullscreen`; the screenshot button may adopt it or keep the hardcoded
glyph — implementation detail, no spec impact).

### D-ux3: Seek = preview + commit-on-release, not live-seek

During drag, the model updates a **preview position** (rendered as a bubble showing human time,
plus the played-bar/knob follow the preview). On release, ONE `seekTo(targetUs)` fires. Rationale:
each kernel-B seek is flush+reseek; a 1-second drag at 60 fps would be ~60 flush+reseeks — a
seek storm that also desyncs audio. Live-seek-during-drag remains a possible later tunable
(throttle to ~4 Hz), but the shipped shape is commit-on-release, matching what the specs delta
says (拖动期间预览反馈, 松手提交).

The same preview mechanism serves BOTH the progress bar drag (ControlPanel) and the
horizontal-swipe seek (GestureLayer): the model exposes a preview position the component
renders, and `release()` commits. One shape, two entry points.

**Panel layout target** (the refinement the specs' 拖动进度条 scenario implies):

```text
+--------------------------------------------------------------+
| [‹]  title                                            [⋯][◉]  |
|                                          [🔒 only in fullscreen]
|                                                              |
|                                                              |
|                      [↺10s]  [▶/⏸]  [↻10s]                    |
|                                                              |
|                                                              |
| 01:23:45  =========O=========buffered====  02:05:10  [⛶]     |
|              ^knob + preview bubble while dragging           |
+--------------------------------------------------------------+
```

Progress bar: rounded, thicker than today's 4 vp default (a `progressThickness` default bump is
a look change the settings default owns, not a new key), with a knob (Circle/Row marker at the
played fraction), a preview bubble (human time, appears only while dragging), the buffered
segment (existing), and human-readable time text at both ends (`01:23:45` / total duration).

### D-ux4: Pause-sticky panel — a playback-state input to PanelModel

`PanelModel` gains a playback-state input: `setPlaying(playing: boolean)`. While not playing,
`arm()` does not schedule the hide (the timer is cancelled or never armed); on resume, the next
`activity()` re-arms. The toggle scenarios in the specs delta cover it: 暂停期间面板不自动隐藏
(WHEN paused + visible + timeout reaches THEN stays shown), and 恢复播放后超时规则重新生效.
This is the one spec-scenario amendment in the change; the model change is small because the
timer logic is already isolated.

**Alternative considered:** the component watches `state` and re-shows — rejected: the model is
where the timer lives, and a component-side watch cannot stop the timer that already fired.

### D-ux5: Zone double-tap — left 1/3 = −step, right 1/3 = +step, center = play/pause

`GestureModel.doubleTap()` gains a position argument (x in px, width in px). The step is a
settings key (双击快进/快退步长, default 10 s). Zones: `x < width/3` → seek to
`position − step·1e6 µs` (clamped ≥ 0); `x > 2·width/3` → seek to `position + step·1e6 µs`
(clamped ≤ duration); center → the existing `verbs.doubleTap()` (play/pause). All existing verbs
preserved — the gate still answers first (`gate('doubleTap')` covers all three zones as one
gesture name; the host vetoing 'doubleTap' vetoes all zones, which is the honest reading of one
gesture).

**Verification note (risk):** `priorityGesture(TapGesture count:2)` vs `gesture(TapGesture
count:1)` — ArkUI may deliver BOTH (the single tap fires while the double is pending, or the
zone action and a panel toggle both happen). The component must suppress the single-tap path
when the position falls in a seek zone: the single-tap handler checks the same zone split and
routes seek-zone taps to `model.activity()` only (no panel toggle), while center taps keep
today's behavior. Device verification during testing decides whether the extra suppression is
needed at all — recorded as a Risk below, not a spec question.

### D-ux6: Long-press speed — hold = 2×, release restores 1× (MX form)

`LongPressGesture` on the gesture surface: on fire, `verbs` gains `setSpeed(rate: number)` —
the model calls `setSpeed(longPressSpeed)` (a settings key, default 2×) and shows feedback;
on release (`onActionEnd`/`onActionCancel`), `setSpeed(1.0)` restores. The value is a settings
key (长按倍速值, default 2) so a host can ship 3×; the specs delta's scenario covers the
per-instance override (实例设 3× → 长按进入 3×，未覆盖实例仍取全局默认 2×).

Gate: long-press joins the gate's gesture-name list ('longPress'); the trigger-condition gate
scenario says a veto must not touch the others — same mechanism, new name.

### D-ux7: Per-instance renderMode path (the aspect-ratio entry)

`PlayerCore.ets:444-455` gates the native `setMode` on `this === nativeOwner`. The change adds
an overrides branch: a non-owner instance that sets `renderMode` writes its override AND calls
the native mode verb scoped to its own handle. PlaybackMachine's overrides already carry a
renderMode field (the plumbing exists); PlayerCore is the only gap. This makes the aspect-ratio
menu entry (画面比例: 自适应/填充/拉伸 → LETTERBOX/CROPFILL/STRETCH) a per-instance operation —
the menu entry the change wires through MenuPanel.

### D-ux8: Volume sensitivity denominator = height

`dragVertical` divides `dyPx` by the denominator passed in. Today GestureLayer passes
`this.midline` (= width/2) as the height denominator — a landscape phone gets a much taller
effective screen than its width, so the same finger travel means different volume change across
devices. Passing the actual container height makes the feel device-independent (one full-height
drag = full volume range, everywhere).

### D-ux9: Side-positioned feedback overlays

Volume feedback: vertical bar on the right side with 🔊 glyph; brightness: vertical bar on the
left with ☀. Both `HitTestMode.None` (the lesson: an overlay that eats the click breaks the next
gesture). Seek feedback: a center pill with human time (e.g. `+12s → 01:35:45`) during
horizontal swipe. These are the component-side shapes; the model keeps producing its feedback
strings, and the style keys (feedbackFontSize/feedbackColor) keep governing the text look. The
overlay shapes are rendering, not new spec text — the 手势控制 requirement already names 进度
预览反馈/音量反馈/亮度反馈, this change gives them a defined shape.

## Risks / Trade-offs

- **[Double-tap vs single-tap double-fire]** → D-ux5's zone-aware single-tap routing is the
  mitigation; device verification decides if the suppression is even needed. Worst case: a
  double-tap in a seek zone also toggles the panel once — visible, fixable in the component
  without touching the model or specs.
- **[Preview position diverges from real position during drag]** → on release the model commits
  the previewed target and the next status poll resumes the real position; the 500 ms panel poll
  must NOT overwrite the preview while a drag is active (the component guards: if dragging, render
  preview, not polled position).
- **[linearGradient typing in strict mode]** → the old comment says the tuple literal is a
  typing argument; D-ux1 resolves it with a typed local array. If the SDK still refuses, fall
  back to the solid color behind a settings key (the scrim color becomes customizable) — the
  gradient stays the default path, the fallback is documented, no spec impact.
- **[Long-press interfering with pan gestures]** → ArkUI resolves pan vs long-press by movement;
  a stationary hold is a long-press, a moving hold is a pan. If device testing shows conflict,
  the long-press gesture gets a lower-priority recognition (component-level, not model).
- **[Settings-key surface growth]** → three new keys (长按倍速值, 双击快进步长, 暂停常驻开关)
  join UI_KEYS/resolveUi/setUiDefault/UI style fields. The 可定制项 spec text already lists them
  (specs delta), so the mechanism change is mechanical; the risk is only forgetting one of the
  four switch sites (UI_KEYS, uiDefault, setUiDefault, resolveUi) — the test asserts all four.
- **[Pause-sticky vs lock interaction]** → locked + paused: the panel already does not auto-hide
  when locked (ControlPanel's existing rule); pause-sticky adds the non-locked paused case. No
  conflict, but the test must cover locked-then-paused-then-resumed to prove the timer re-arms.

## Migration Plan

No data migration. The changes are additive to the settings mechanism and behavior-preserving
at defaults: an unwired host sees the same verbs, plus the new interaction shapes (which are the
point). The demo's Index.ets gains the aspect-ratio entry + menu usage as the tester-facing
proof; the SMB password rule is untouched (the tester's field stays theirs). Rollback = revert
the commits; no state to clean.

## Open Questions

- Whether the emulator's gesture injection can exercise zone double-tap reliably (injection goes
  through `executeShellCommand` uitest; a double-tap at a specific x may need two clicks at the
  same coordinate — implementation decides, no spec impact).
- Whether live-seek-during-drag (throttled) is ever wanted after this ships — deferred by design
  (proposal's non-goals), answerable later without changing anything here.