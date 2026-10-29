/*
 * Task 3.5's loading indicator — the ui-layer 加载与提示 requirement's first component.
 * The split again: LoadingModel lives in UiSettings.ets (pure, imports nothing — the
 * visibility rules are testable there); this file is the thin ArkUI over it.
 *
 * THE SPEC'S SCENARIO: 网络波动导致缓冲 → 显示加载指示，恢复后自动消失.  The model answers
 * startup too — the ring starts empty, so the first 'buffering' edge fires before the first
 * frame lands, which makes the startup case the SAME mechanism (the spec's 起播/缓冲期间显示
 * is one rule, not two).  The host wires PlayerCore.onEvent's 'buffering'/'buffered' types
 * (native emits them at the ring's dry/refilled edges — audio.c) and the prepare edge to
 * model.setStarting.
 *
 * The color is the settings-api's 加载指示颜色 (the default is the shipped white).  The
 * indicator never eats input — 3.2's lesson (HitTestMode.None): a feedback layer that swallows
 * a touch breaks the spec's "shown DURING" promise.
 */
import { UiStyle, resolveUi, uiDefault, LoadingModel } from './UiSettings';

@Component
export struct LoadingIndicator {
  model: LoadingModel = new LoadingModel();
  style: UiStyle = resolveUi(uiDefault);
  @State visible: boolean = false;

  aboutToAppear(): void {
    this.visible = this.model.visible;
    this.model.onVisibleChange = (v: boolean) => { this.visible = v; };
  }

  aboutToDisappear(): void {
    this.model.onVisibleChange = null;
  }

  build() {
    if (this.visible) {
      LoadingProgress()
        .width(48).height(48)
        .color(this.style.loadingColor)
        .hitTestBehavior(HitTestMode.None)
    }
  }
}
