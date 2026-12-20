/*
 * refine-player-ux 2.2 (D-ux3) — the pure seek-preview shape, one test class per the task's
 * verification list: N move events produce 0 kernel seeks; release produces 1 seek at the
 * previewed target; clamping at both ends; a status poll during an active drag does not
 * overwrite the preview.  Plus the second entry point: ControlPanel's progress drag feeds the
 * SAME preview and commit (previewSeek).  Pure like the rest of this layer — no ArkUI.
 *
 * WHY the shape changed: kernel B's seek is flush+reseek; a 1-second drag at 60 fps would be
 * ~60 flush+reseeks — a seek storm that desyncs audio.  The drag previews, the release seeks
 * once.  The anchor (seekBaseUs) is what makes the preview stable across the panel's 500 ms
 * status poll.
 */
import { describe, it, expect } from '@ohos/hypium';
import { GestureModel } from '../../../../Index';
import { GestureVerbs } from '../../../../Index';

export default function seekPreviewTest() {
  describe('SeekPreview', () => {
    /* The heart of D-ux3: five move events, zero kernel seeks; the release fires exactly one,
     * at the previewed target. */
    it('n_moves_produce_zero_seeks_release_produces_one', 0, () => {
      const seeks: number[] = [];
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      m.setStatus(0, 60000000);
      for (let i = 1; i <= 5; i++)
        m.swipeHorizontal(i * 100, 1000);            /* the drag's moves: preview only */
      expect(seeks.length).assertEqual(0);
      expect(m.seeking()).assertTrue();               /* the preview is live */
      expect(m.previewPositionUs()).assertEqual(30000000); /* 500 px / 1000 px * 60 s = 30 s */
      m.release();
      expect(seeks.length).assertEqual(1);             /* 松手即生效 — the ONE seek */
      expect(seeks[0]).assertEqual(30000000);          /* at the previewed target */
      expect(m.seeking()).assertFalse();               /* the preview is spent */
      expect(m.previewPositionUs()).assertEqual(0);    /* reads fall back to the polled position */
    })

    /* Both clamp ends: the preview never leaves [0, duration], so the commit never needs to
     * rescue it — but release() clamps too (the task names both ends). */
    it('clamps_at_both_ends', 0, () => {
      const seeks: number[] = [];
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      m.setStatus(0, 10000000);
      m.swipeHorizontal(-100000, 1000);                /* a huge left swipe from 0 */
      expect(m.previewPositionUs()).assertEqual(0);    /* clamped low */
      m.release();
      expect(seeks[0]).assertEqual(0);
      m.setStatus(9500000, 10000000);
      m.swipeHorizontal(100000, 1000);                 /* a huge right swipe from 9.5 s */
      expect(m.previewPositionUs()).assertEqual(10000000);  /* clamped high */
      m.release();
      expect(seeks[1]).assertEqual(10000000);
    })

    /* The poll-vs-preview hazard: the panel polls status every 500 ms DURING a drag.  The
     * anchor (seekBaseUs) captured at drag start keeps the preview stable — a mid-drag poll
     * moves positionUs, not the preview's base. */
    it('poll_during_drag_does_not_overwrite_preview', 0, () => {
      const seeks: number[] = [];
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      m.setStatus(1000000, 60000000);
      m.swipeHorizontal(200, 1000);                    /* preview: 1 s + 12 s = 13 s */
      expect(m.previewPositionUs()).assertEqual(13000000);
      m.setStatus(5000000, 60000000);                  /* the poll lands mid-drag */
      m.swipeHorizontal(200, 1000);                    /* same finger offset, new poll */
      expect(m.previewPositionUs()).assertEqual(13000000);  /* anchored: unchanged */
      m.release();
      expect(seeks[0]).assertEqual(13000000);          /* not 17 s from the polled position */
    })

    /* Entry point 2 (D-ux3, one shape two entry points): the panel's progress drag feeds the
     * same previewSeek path — same clamps, same one-commit-on-release. */
    it('panel_drag_feeds_the_same_preview_and_commit', 0, () => {
      const seeks: number[] = [];
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      m.setStatus(0, 10000000);
      m.previewSeek(7000000);                          /* the panel's knob at 7 s */
      expect(m.seeking()).assertTrue();
      expect(seeks.length).assertEqual(0);             /* still preview-only */
      m.release();
      expect(seeks.length).assertEqual(1);
      expect(seeks[0]).assertEqual(7000000);
      m.previewSeek(-5);                               /* below zero */
      m.release();
      expect(seeks[1]).assertEqual(0);
      m.previewSeek(20000000);                         /* above duration */
      m.release();
      expect(seeks[2]).assertEqual(10000000);
    })
  })
}