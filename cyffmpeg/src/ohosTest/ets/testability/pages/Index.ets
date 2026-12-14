/*
 * Task 3.3 (split-cyffmpeg-engine) — the engine test module's stage page.  TestAbility loads
 * this on window-stage create; for the engine's first tests (shape + prepare/play — no UI) a
 * plain page is enough.  The list/gesture stage cyplayer hosts lands here when the test split
 * (tasks 4.1/4.2) moves UI-driving suites into the engine module.
 */
@Entry
@Component
struct TestStage {
  build() {
    Column() {
      Text('cyffmpeg test stage')
        .fontSize(16)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
