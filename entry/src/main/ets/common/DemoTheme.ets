/*
 * Demo visual tokens — mirror the player's UI design (the HTML design's :root):
 *   --accent #3ddc97 · --accent-soft rgba(61,220,151,.18) · --txt #f4f6fa
 *   --panel #171a22 · --line rgba(255,255,255,.09) · page streak #1b1e28 -> #08090c
 * Shared by every demo page (Index / ListDemo / IconWall / KernelFFmpeg / KernelSystem)
 * so the harness looks like the product it demonstrates.
 */
export const D_ACCENT: string = '#3ddc97';
export const D_ACCENT_SOFT: string = '#2E3ddc97';
export const D_ON_ACCENT: string = '#06231A';
export const D_TXT: string = '#f4f6fa';
export const D_SUB: string = '#B8FFFFFF';
export const D_MUTED: string = '#8e94a3';
export const D_PANEL: string = '#171a22';
export const D_PANEL_HI: string = '#1E222D';
export const D_LINE: string = '#17FFFFFF';
export const D_INPUT: string = '#10131A';
export const D_WELL: string = '#0B0E14';
export const D_BG: Array<[ResourceColor, number]> = [
  ['#1b1e28', 0.0],
  ['#0d1017', 0.5],
  ['#08090c', 1.0],
];