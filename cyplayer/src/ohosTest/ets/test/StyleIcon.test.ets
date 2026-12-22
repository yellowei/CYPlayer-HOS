/*
 * player-ui-polish 1.4 — the icon convention's pure half: the branch choice ('' = built-in
 * vector, non-empty = glyph text) and the key→resource mapping coverage.  The pixels are the
 * demo's by-hand surface (the icon wall page + the panel), the standing UI-layer split.
 * StyleIcon is INTERNAL (not on Index — PublicSurface stays unmoved), so the import is by
 * relative path, the Internal.ets convention.
 */
import { describe, it, expect } from '@ohos/hypium';
import { useBuiltinIcon, iconResource } from '../../../../Internal';
import { UI_KEYS } from '../../../../Index';

export default function styleIconTest() {
  describe('StyleIcon', () => {
    it('empty_string_means_builtin_and_nonempty_means_glyph', 0, () => {
      expect(useBuiltinIcon('')).assertTrue();        /* the factory default → the vector */
      expect(useBuiltinIcon('▶')).assertFalse();      /* the legacy glyph path stands */
      expect(useBuiltinIcon('🎬')).assertFalse();
      expect(useBuiltinIcon(' ')).assertFalse();      /* only the EMPTY string is built-in */
    })

    it('every_icon_settings_key_has_a_builtin_resource', 0, () => {
      let iconKeys = 0;
      for (const k of UI_KEYS) {
        if (k.indexOf('icon') === 0) {
          iconKeys++;
          expect(iconResource(k) !== null).assertTrue();   /* the mapping covers the key */
        }
      }
      expect(iconKeys).assertEqual(11);               /* 9 original + iconCast + iconScreenshot */
    })

    it('the_feedback_and_chrome_glyphs_map_and_unknown_keys_do_not', 0, () => {
      const extras: string[] = ['next', 'close', 'check', 'sun', 'volume', 'zoneBack', 'zoneForward'];
      for (const k of extras) {
        expect(iconResource(k) !== null).assertTrue();
      }
      expect(iconResource('noSuchIcon') === null).assertTrue();   /* unknown → the caller's text */
      expect(iconResource('') === null).assertTrue();
    })
  })
}