import { CYPLAYER_SCAFFOLD } from 'cyplayer';

@Entry
@Component
struct Index {
  @State scaffold: boolean = CYPLAYER_SCAFFOLD;

  build() {
    Column() {
      Text('CYPlayer scaffold')
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
      Text('HAR import OK: ' + this.scaffold)
        .fontSize(16)
        .margin({ top: 12 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
