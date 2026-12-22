/*
 * player-ui-polish 1.4 (D2): the shared icon renderer — the ONE place the "empty string =
 * built-in vector, non-empty = glyph text" convention lives.  Every icon site (panel buttons,
 * menu chrome, gesture feedback) renders through this component, so the settings-api contract
 * (图标键空串回落内置矢量 / 非空字形兼容) is enforced once, not per call site.
 *
 * WHY fill-path SVGs (D1): ArkUI Image.fillColor() replaces an SVG's `fill`, NOT its `stroke`
 * (measured platform fact).  The shipped ic_cy_*.svg files are fill-path redraws of the Lucide
 * originals kept in cyplayer/icons-src/ (ISC, LICENSES/lucide-ISC.txt) — that is what makes
 * theme tinting (white normal / accent active) work with a plain Image.
 *
 * The pure half (useBuiltinIcon + iconResource) is what ohosTest drives (StyleIcon.test):
 * the branch choice and the key→resource mapping coverage.  The pixels are the demo's by-hand
 * surface, the standing UI-layer split.  NOT exported from Index — this is internal rendering
 * plumbing, not a consumer promise (PublicSurface.test stays unmoved).
 */

/* The convention's branch: '' (the factory default) → the built-in vector; anything else →
 * the host's glyph text, rendered exactly as before player-ui-polish. */
export function useBuiltinIcon(value: string): boolean {
  return value === '';
}

/* Key→resource mapping.  The eleven icon* settings keys plus the non-settings feedback/chrome
 * glyphs (zone directions, sun/volume, close/check/next) — one table so a new icon lands in one
 * place.  null = no built-in for that key (the caller's glyph text is all there is). */
export function iconResource(key: string): Resource | null {
  switch (key) {
    case 'iconBack': return $r('app.media.ic_cy_back');
    case 'iconPlay': return $r('app.media.ic_cy_play');
    case 'iconPause': return $r('app.media.ic_cy_pause');
    case 'iconReplay': return $r('app.media.ic_cy_replay');
    case 'iconFullscreen': return $r('app.media.ic_cy_fullscreen');
    case 'iconLock': return $r('app.media.ic_cy_lock');
    case 'iconUnlock': return $r('app.media.ic_cy_unlock');
    case 'iconPreview': return $r('app.media.ic_cy_preview');
    case 'iconMore': return $r('app.media.ic_cy_more');
    case 'iconCast': return $r('app.media.ic_cy_cast');
    case 'iconScreenshot': return $r('app.media.ic_cy_screenshot');
    case 'next': return $r('app.media.ic_cy_next');
    case 'close': return $r('app.media.ic_cy_close');
    case 'check': return $r('app.media.ic_cy_check');
    case 'sun': return $r('app.media.ic_cy_sun');
    case 'volume': return $r('app.media.ic_cy_volume');
    case 'zoneBack': return $r('app.media.ic_cy_rewind');
    case 'zoneForward': return $r('app.media.ic_cy_fastforward');
    default: return null;
  }
}

/* The renderer.  `glyph` is the resolved settings value (or '' for always-built-in sites);
 * `iconKey` names the mapping row; size/color are the call site's look.  Inside a Button the
 * child keeps default hit-testing (the Button owns the click); standalone overlay sites pass
 * HitTestMode.None themselves on the container, the standing overlay lesson. */
@Component
export struct StyleIcon {
  /* @Prop (2026-12-22): plain fields only take their value at construction — the play/pause
   * button passed state-dependent keys and the icon never switched.  One-way sync so a host's
   * re-render (e.g. ControlPanel.state) updates the glyph in place. */
  @Prop glyph: string = '';
  @Prop iconKey: string = '';
  @Prop iconSize: number = 18;
  @Prop iconColor: ResourceColor = Color.White;

  build() {
    if (useBuiltinIcon(this.glyph) && iconResource(this.iconKey) !== null) {
      Image(iconResource(this.iconKey))
        .width(this.iconSize).height(this.iconSize)
        .fillColor(this.iconColor)
        .objectFit(ImageFit.Contain)
    } else {
      /* The legacy path, verbatim: the host's glyph as text (fontSize follows the icon size —
       * the pre-polish sites used fontSize ≈ the button's icon size). */
      Text(this.glyph)
        .fontSize(this.iconSize)
        .fontColor(this.iconColor)
    }
  }
}