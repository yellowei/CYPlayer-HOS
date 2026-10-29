/*
 * Task 3.4's wiring floor — the one place the breakpoint model touches a real window.
 * Breakpoint.ets is pure and imports nothing (the split 3.1–3.3 established); THIS file is the
 * floor that isn't: it listens to the window and feeds the tracker real widths.
 *
 * THE ROUTE is the window's own `on('windowSizeChange')` (measured present in this SDK), not
 * the guide's per-breakpoint mediaquery listeners: one listener, the exact width, and it fires
 * for every cause the spec names — rotation, resize, fold open/close — because they all end as
 * a window size change.  Sizes arrive in PX; the model speaks vp (the system breakpoint table
 * is a vp table), so the density conversion lives here and only here.
 *
 * One tracker per window is the shape: a host that wants one listener for the whole player
 * attaches once and hands the same tracker to every panel (the panels mirror it into @State);
 * a panel left alone makes its own.  attachBreakpoint returns the detach — components call it
 * in aboutToDisappear, and the test that drives the real window does the same.
 */
import { window, display } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BreakpointTracker } from './Breakpoint';

export async function attachBreakpoint(ctx: common.Context, tracker: BreakpointTracker):
    Promise<() => void> {
  const density = display.getDefaultDisplaySync().densityPixels;
  const w = await window.getLastWindow(ctx);
  const cb = (size: Size) => { tracker.setWidth(size.width / density); };
  w.on('windowSizeChange', cb);
  /* Seed the current state — the window route only fires on CHANGE, and a panel that appears
   * mid-fold (or mid-rotation) should already show the layout it reflowed to. */
  const rect = w.getWindowProperties().windowRect;
  tracker.setWidth(rect.width / density);
  return () => { w.off('windowSizeChange', cb); };
}
