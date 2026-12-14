# Third-party licenses

The library's own code is MIT (see `LICENSE`) — the decision is D12 in
`openspec/changes/port-cyplayer-to-harmonyos/design.md`, and the table below is its
measured ledger (each license read from the component's own LICENSE/COPYING file,
2026-10 — not from GitHub's spdx field).  The texts ship in `LICENSES/`.

| Component | License | Text | Notes |
|---|---|---|---|
| FFmpeg 7.1.5 | LGPL-3.0-or-later | `LICENSES/FFmpeg-LGPL-3.0.txt` | Not 2.1 — mbedtls forces `--enable-version3` (configure line 4508), which lands the build on lgplv3 (line 4513).  No GPL-only components are enabled (x264 is not in the package); pure decode does not trigger GPL. |
| libsmb2 6.2 | LGPL-2.1-or-later | `LICENSES/libsmb2-LGPL-2.1.txt` | The lib + include parts (the COPYING says so, and those are the parts in the package).  BSD-2 covers only `examples/`, which is not built (`ENABLE_EXAMPLES=Off`). |
| mbedtls 3.6.7 | Apache-2.0 (dual Apache-2.0 OR GPL-2.0-or-later; we take the Apache side) | `LICENSES/mbedtls-Apache-2.0.txt` | The TLS provider (D14).  Apache-2.0 requires keeping the license text — it ships. |
| sonic | Apache-2.0 | `LICENSES/sonic-Apache-2.0.txt` | Repo `waywardgeek/sonic`.  Apache-2.0 text ships. |
| dav1d 1.5.4 | BSD-2-Clause | `LICENSES/dav1d-BSD-2.txt` | The AV1 software decoder (dav1d-av1).  Statically linked; the linked `.so` keeps its copyright notice through this file, which ships in the HAR.  One more permissive component — it does not change the LGPL analysis below. |
| zlib 1.3.1 | zlib license | `LICENSES/zlib.txt` | Statically linked into the delivered `.so` (FFmpeg's dependency).  The text is the canonical zlib license as printed in zlib.h. |

**The obligations "unify under MIT" does not remove:** the components statically
linked into the delivered `.so` include two LGPLs of different families — FFmpeg
(LGPL-3.0+, because of mbedtls) and libsmb2 (LGPL-2.1+).  Both require providing
object files or source for static links (their each §6); LGPL-3's §6 adds the
"Installation Information" clause for user products — whether it binds a
boot-chain-locked device is a call to make before publishing, not a footnote
(D12).  The Apache-2.0 components (mbedtls's Apache side, sonic) require keeping
their license texts — they ship in `LICENSES/`.

`pkgconf` (in `third_party/src/`) is a build-time tool only — nothing of it links
into the delivered artifacts.
