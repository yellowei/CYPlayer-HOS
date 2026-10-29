/*
 * Task 3.4's breakpoint model — the ui-layer spec's 响应式布局 requirement, and design D11's
 * ArkUI breakpoint system (断点重排, NOT a line-by-line translation of the source project's
 * Masonry constraints — D11 says so in as many words).
 *
 * THE SPLIT IS THE SAME ONE 3.1–3.3 established: this file is the pure logic — the tier table,
 * the per-tier layout parameters, the tracker — and it imports NOTHING, so ohosTest drives it
 * directly.  The mediaquery/window wiring lives one floor up, in the components (they are the
 * ArkUI files; the official route is UIContext.getMediaQuery().matchMediaSync, and the window
 * route is on('windowSizeChange') — both measured present in this SDK).
 *
 * THE TIER TABLE is the system's own breakpoint table (the responsive-layout guide's numbers,
 * the same ones GridRow uses): xs < 320, sm [320,600), md [600,840), lg [840,1440), xl >= 1440,
 * all in vp.  The four form factors the task names land on it as: phone -> sm, foldable OPEN
 * -> md, tablet -> lg, 2in1 -> xl (a 2in1's usual minimum width is 1280 px, which is lg at the
 * default density and xl once the density is the 2in1's own — the table does not care which
 * physical device reports the width, and that is exactly why a breakpoint system beats
 * per-device layout here).
 *
 * THE NO-OVERFLOW CONTRACT ("四种形态无溢出截断") is stated as arithmetic, not as a screenshot:
 * at each tier's MINIMUM width, the control row (back + title + three buttons + gaps + padding)
 * must fit, and the menu's width must not exceed the container.  Text truncation is by ellipsis
 * BY DESIGN (the title is one line at every tier — the spec asks for no CLIPPED CONTROLS, and
 * an ellipsized title is the honest answer at every width).  ohosTest asserts the arithmetic
 * for all four form factors; the emulator tests the mechanism (rotation and resize both move
 * the tier, and the layout follows immediately — 旋转即时重排).
 */

/* The tier names, as the system's own table spells them. */
export type BreakpointTier = 'xs' | 'sm' | 'md' | 'lg' | 'xl';

/* The system breakpoint table's boundaries, in vp (the guide's numbers: 320/600/840/1440). */
export const BP_BOUNDARIES: number[] = [320, 600, 840, 1440];

/* The minimum width of each tier — the width the overflow contract is checked at (the worst
 * case: the narrowest window that still counts as this tier). */
export const BP_TIER_MIN: number[] = [0, 320, 600, 840, 1440];

export function breakpointForWidth(widthVp: number): BreakpointTier {
  if (widthVp < BP_BOUNDARIES[0])
    return 'xs';
  if (widthVp < BP_BOUNDARIES[1])
    return 'sm';
  if (widthVp < BP_BOUNDARIES[2])
    return 'md';
  if (widthVp < BP_BOUNDARIES[3])
    return 'lg';
  return 'xl';
}

/* What a panel is allowed to vary per tier.  The components read these and nothing else —
 * that is the contract that makes "no overflow at any form factor" checkable: the numbers are
 * here, the arithmetic is in the test, the pixels just follow. */
export interface LayoutPanel {
  tier: BreakpointTier;
  hPaddingVp: number;        /* the panels' horizontal inset — grows with the screen */
  buttonSizeVp: number;      /* touch target — the guide's floor is 48 vp from md up */
  gapVp: number;             /* spacing between controls in a row */
  titleMaxLines: number;     /* 1 at every tier — ellipsis is the designed truncation */
  menuSidePanel: boolean;    /* xs/sm: the bottom sheet it has always been.  md+: a right-side
                              * panel — the reference project's landscape menu, which is what
                              * a wide window has room for (D11's reflow, not a translation) */
  menuWidthVp: number;       /* the side panel's width; 0 = full width (the sheet) */
  maxContentWidthVp: number; /* the content column's cap on wide screens (the 2in1 reflow) */
}

/* The per-tier parameter table.  Values are the guide's own guidance (48 vp targets from md up,
 * larger insets on wider tiers); the shape choices (sheet vs side panel) are D11's. */
export function layoutFor(tier: BreakpointTier): LayoutPanel {
  if (tier === 'xs')
    return { tier: 'xs', hPaddingVp: 8, buttonSizeVp: 44, gapVp: 8, titleMaxLines: 1,
      menuSidePanel: false, menuWidthVp: 0, maxContentWidthVp: 0 };
  if (tier === 'sm')
    return { tier: 'sm', hPaddingVp: 8, buttonSizeVp: 44, gapVp: 8, titleMaxLines: 1,
      menuSidePanel: false, menuWidthVp: 0, maxContentWidthVp: 0 };
  if (tier === 'md')
    return { tier: 'md', hPaddingVp: 16, buttonSizeVp: 48, gapVp: 12, titleMaxLines: 1,
      menuSidePanel: true, menuWidthVp: 320, maxContentWidthVp: 0 };
  if (tier === 'lg')
    return { tier: 'lg', hPaddingVp: 24, buttonSizeVp: 48, gapVp: 16, titleMaxLines: 1,
      menuSidePanel: true, menuWidthVp: 400, maxContentWidthVp: 0 };
  return { tier: 'xl', hPaddingVp: 24, buttonSizeVp: 56, gapVp: 16, titleMaxLines: 1,
    menuSidePanel: true, menuWidthVp: 480, maxContentWidthVp: 1200 };
}

/* The control row the contract checks: back + title + more + screenshot + fullscreen, i.e.
 * four buttons, a gap between each neighbour, and the panel's padding on both edges.  The
 * title's share is whatever is left — it ellipsizes — so the row fits iff the buttons, the
 * gaps and the padding fit.  The arithmetic lives here so the component and the test agree. */
export function controlRowMinWidthVp(l: LayoutPanel, buttons: number): number {
  return buttons * l.buttonSizeVp + (buttons - 1) * l.gapVp + 2 * l.hPaddingVp;
}

/* The tracker: width in vp in, tier + layout out, onChange fires when the TIER moves (the
 * reflow event — a width change inside the same tier changes nothing the panels draw).  Pure;
 * the components feed it from mediaquery/windowSizeChange, the test feeds it numbers directly. */
export class BreakpointTracker {
  widthVp: number = 0;
  tier: BreakpointTier = 'sm';
  layout: LayoutPanel = layoutFor('sm');
  onTierChange: ((tier: BreakpointTier, layout: LayoutPanel) => void) | null = null;

  setWidth(widthVp: number): void {
    this.widthVp = widthVp;
    const t = breakpointForWidth(widthVp);
    if (t === this.tier)
      return;
    this.tier = t;
    this.layout = layoutFor(t);
    if (this.onTierChange)
      this.onTierChange(t, this.layout);
  }
}
