/*
 * The test module's page — the Hello World scaffold, repurposed as the gesture-injection
 * test's stage (task 3.2): it hosts the HAR's GestureLayer with verbs wired to the shared
 * recorder, and the test injects real gestures at it through uitest.  The model gets a
 * status up front because the page has no player — the swipe math needs a duration.
 */
import { GestureModel, GestureLayer } from '../../../../../Index';
import { recorder } from '../../shared/InjectionRecorder';

@Entry
@Component
struct Index {
  private model: GestureModel = new GestureModel({
    seekTo: (t: number) => { recorder.seek.push(t); },
    setVolume: (v: number) => { recorder.volume.push(v); },
    setBrightness: (l: number) => { recorder.brightness.push(l); },
    panelTap: () => { recorder.taps++; },
    doubleTap: () => { recorder.doubleTaps++; },
  });

  aboutToAppear() {
    this.model.setStatus(0, 10000000);   /* 10 s of room to move in, position at the top */
  }

  build() {
    Column() {
      GestureLayer({ model: this.model })
    }
    .width('100%').height('100%')
  }
}
