/*
 * Task 3.6 — the subtitle display end: the ui-layer/player-core-ffmpeg 字幕轨 requirement's
 * other half (the source project had decode+parse and no display; 2.9 built the parse, this is
 * the screen).  The split is the house's: SubtitleModel is pure (imports nothing — the spec's
 * scenarios run against it in ohosTest), SubtitleView below is thin ArkUI over it.
 *
 * THE SHAPE THE SPEC DRAWS: 字幕 SHALL 在播放中即时上屏 — the bridge lands a 'subtitle' event
 * when the packet DECODES, and the playback loop paces in real time, so decode-time IS
 * display-time (the parse layer's measured +23 ms rides along honestly).  seek 后 SHALL 与新
 * 位置对齐、不残留 — the loop fires 'subtitle-clear' the moment a seek flushes the decoder, and
 * the events after the seek are the ones that start at or after the target (the measured
 * input-seek semantics, recorded in subtitles.h and the golden).
 *
 * THE MODEL'S INPUTS: feed(positionUs, startUs, endUs, text) — the host passes the current
 * position (playbackStatus, the bridge's own numbers) because the window is media time and the
 * model must know where "now" is to schedule the unshow.  clear() is the seek/switch edge.
 * The component mirrors current into @State; the settings-api's customization list does NOT
 * name a subtitle style (its items are the panel's buttons and bars), so the view's look is
 * its own default — and the label never eats input (3.2's lesson: HitTestMode.None).
 */

/* Pure — the test drives this directly. */
export class SubtitleModel {
  current: string = '';                 /* what the display shows; '' = nothing on screen */
  private timer: number = -1;           /* the unshow, scheduled in wall-clock ms */
  onTextChange: ((text: string) => void) | null = null;

  feed(positionUs: number, startUs: number, endUs: number, text: string): void {
    this.cancel();
    this.setText(text);
    /* Show from now until the window's end; a cue whose start is still ahead waits its
     * remaining window from its start (the fixture's cues are back-to-back, so the tests see
     * immediate display — the spec's 即时上屏). */
    const remainingMs = (endUs - Math.max(positionUs, startUs)) / 1000;
    if (remainingMs > 0)
      this.timer = setTimeout(() => { this.timer = -1; this.setText(''); }, remainingMs);
  }

  /* The seek/switch edge — 不残留旧字幕. */
  clear(): void {
    this.cancel();
    this.setText('');
  }

  dispose(): void {
    this.cancel();
    this.onTextChange = null;
  }

  private setText(t: string): void {
    if (this.current === t)
      return;
    this.current = t;
    if (this.onTextChange)
      this.onTextChange(t);
  }

  private cancel(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }
}

/* The wiring.  Bottom-center, the house's feedback idiom (the gesture label's shape), and
 * HitTestMode.None for the same reason 3.2 learned: a display layer that swallows a touch
 * breaks the gesture spec's promises. */
@Component
export struct SubtitleView {
  model: SubtitleModel = new SubtitleModel();
  @State text: string = '';

  aboutToAppear(): void {
    this.text = this.model.current;
    this.model.onTextChange = (t: string) => { this.text = t; };
  }

  aboutToDisappear(): void {
    this.model.onTextChange = null;
  }

  build() {
    if (this.text !== '') {
      Text(this.text)
        .fontSize(18).fontColor(Color.White)
        .textAlign(TextAlign.Center)
        .padding(8).backgroundColor('#66000000').borderRadius(4)
        .margin({ bottom: 24 })
        .hitTestBehavior(HitTestMode.None)
    }
  }
}
