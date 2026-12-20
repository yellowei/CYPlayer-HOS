# Tasks

## 1. Settings keys (UiSettings foundation)

- [x] 1.1 Add the three new interaction keys — 长按倍速值 (default 2×), 双击快进/快退步长 (seconds, default 10), 暂停期间面板不自动隐藏开关 (default on) — to all four UiSettings switch sites (UI_KEYS, uiDefault, setUiDefault, resolveUi) plus UiStyle fields and uiDefaults; extend UiSettings.test to assert all four switch sites per key: isUiKey accepts it, the global default resolves when unset, an instance override wins, and resolveUi carries the override field-by-field.

## 2. Seek interaction shape (D-ux3)

- [x] 2.1 Add a pure human-readable time formatter (µs → `01:23:45` shape for both position and total-duration ends, with a fallback when duration is unknown) as an ArkUI-free helper; verify with unit tests covering sub-hour, ≥1-hour, and unknown-duration cases.
- [x] 2.2 Rework GestureModel's horizontal swipe from per-event `seekTo` (the live-seek shape) to preview+commit: the swipe updates a preview position — one shape, two entry points, also fed by ControlPanel's progress drag — and `release()` fires exactly ONE `seekTo(targetUs)` clamped to [0, duration]; add a pure seek-preview test class asserting N move events produce 0 kernel seeks, release produces 1 seek at the previewed target, clamping at both ends, and that a status poll during an active drag does not overwrite the preview.
- [x] 2.3 Rebuild ControlPanel's progress bar as a drag target per D-ux3's layout target: bump the `progressThickness` default (rounded, thicker than today's 4 vp), a knob at the played fraction that follows the preview, a preview bubble showing human time only while dragging, and human-readable time text at both ends; the component renders the preview position — not the 500 ms-polled position — while dragging; extend ControlPanel.test so a simulated drag drives the preview and commits exactly one seek.

## 3. Gesture vocabulary (D-ux5, D-ux6, D-ux8)

- [x] 3.1 Zone-aware double-tap: `GestureModel.doubleTap()` gains a position argument (x in px, width in px) — left 1/3 seeks `position − step·1e6 µs` (clamped ≥ 0), right 1/3 seeks `position + step·1e6 µs` (clamped ≤ duration), center keeps the existing play/pause; the step reads from 双击快进步长; extend GestureLayer.test for the three zones, clamping at both ends, and a 'doubleTap' gate veto covering all zones as one gesture name.
- [x] 3.2 Long-press speed: `GestureVerbs` gains `setSpeed(rate)`; the component adds a LongPressGesture that fires `verbs.setSpeed(长按倍速值)` and restores `setSpeed(1.0)` on onActionEnd/onActionCancel; 'longPress' joins the gate's gesture-name list; verify with the specs' per-instance scenario: an instance setting 3× enters 3× on long-press, an instance without the override takes the global default 2×, and release restores 1×.
- [x] 3.3 Fix the volume sensitivity denominator: `dragVertical` divides `dyPx` by the actual container height instead of the width/2 midline; verify with a test that a full-height vertical drag spans the full volume range independent of width (device-independent feel).
- [x] 3.4 Single-tap zone routing (D-ux5's double-fire mitigation): the component routes a single tap falling in a seek zone to `model.activity()` only (no panel toggle) while center taps keep today's behavior; verify on device that a double-tap in a seek zone seeks without the panel flashing — record the device result in this ledger (if ArkUI does not double-fire at all, the routing stays harmless). Device result (DEL-AL20, 2026-12-20): GestureInjection 8/8 + GestureLayer 14/14 green. A zone double-click sought (seek.length==1) with taps==0 (no panel flash) and doubleTaps==0 (the zone path rides the seekTo verb, never the center delegate); a zone single-click alone left taps==0. The panelActivity probe read 0: ArkUI's priority recognizer suppressed the single-tap path entirely under the double-click, so there is no double-fire to mitigate — the routing stays harmless insurance (its suppression half is still the point), and the re-arm half covers hosts that do deliver the path.

## 4. Panel & entries (D-ux4, D-ux7)

- [ ] 4.1 Pause-sticky panel: `PanelModel` gains a playback-state input `setPlaying(playing: boolean)` — while not playing, `arm()` does not schedule the hide; on resume the next `activity()` re-arms; add a pure pause-sticky test class covering the specs' scenarios (paused + visible + timeout reached → stays shown; resume → the timeout rule takes effect again), including the locked→paused→resumed sequence from the design's risks.
- [ ] 4.2 Make fullscreen state real: PlayerView stops hardcoding `isFullscreen: false` — ControlPanel's `fullscreen()` result flows into the panel state so the lock button renders in fullscreen and the lock's panel-suppression engages; verify on device: enter fullscreen → lock button appears → lock → taps do not toggle the panel → unlock restores normal tapping.
- [ ] 4.3 Wire the dead `onMore`: PlayerView owns a MenuModel instance and the panel's more button opens it (MenuPanel renders `visibleEntries()` beneath the panel); extend the tests so tapping more opens the model and menu entries render from host-supplied data (MenuPanel.test / ControlPanel.test extension).
- [ ] 4.4 Per-instance renderMode path: PlayerCore's nativeOwner-only gate gains an overrides branch — a non-owner instance setting `renderMode` writes its override AND calls the native mode verb scoped to its own handle; verify by extending MultiInstance.test: a second instance's renderMode change moves that instance's mode without moving the owner's.
- [ ] 4.5 Aspect-ratio entry + demo proof: the 画面比例 menu entry (自适应/填充/拉伸 → LETTERBOX/CROPFILL/STRETCH) is built on the per-instance path and Index.ets gains the menu usage as the tester-facing proof; verify by building the demo and tapping the entry — that instance's picture changes shape.

## 5. Visual polish (D-ux1, D-ux2, D-ux9)

- [ ] 5.1 Gradient scrim replaces the flat `#99000000`: a vertical `linearGradient` (top/bottom dark → middle transparent) with a typed local colors array (the strict-mode typing argument); if the SDK still refuses, fall back to a solid scrim color behind a settings key and record it here; verify the build compiles and an on-device screenshot shows the gradient framing the controls.
- [ ] 5.2 Panel show/hide animation on the visible toggle (motion within the existing panel structure, no new gesture verbs); verify on device that the panel fades in/out smoothly and the tap toggle still works (no gesture regression).
- [ ] 5.3 Side-positioned feedback overlays per D-ux9: volume = vertical bar on the right with 🔊, brightness = vertical bar on the left with ☀, seek = center pill with human time during a horizontal swipe; all `HitTestMode.None`; text look stays governed by the existing feedbackFontSize/feedbackColor keys; verify the overlays do not eat the next click (the standing overlay lesson) and an on-device visual check of all three shapes.

## 6. Integration

- [ ] 6.1 Full-suite regression: `./scripts/build.ps1 test`, then run the full cyplayer@ohosTest suite on the emulator — the existing panel/gesture/settings/injection classes stay green alongside the new ones; record any device-vs-emulator branch facts encountered.

## Workflow follow-up

- Ledger convention: one commit per task, flipping the checkbox as each lands (CLAUDE.md).
- Device-verification pass for the device-pending clauses: 3.4's double-fire answer, 5.1's gradient typing outcome, and gesture feel (zone taps, long-press vs pan conflict).
- Archive the change (`/opsx:archive`) once the review requirements are satisfied.