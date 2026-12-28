# Scrolling Text fonts

Copied unchanged from WLED (`wled00/src/font/`, WBF format) by
`tools/port_wled_fx.py`. Font numbers as the effect's "Font size" slider:

| # | File | Source and licence (as stated in the file) |
|---|---|---|
| 0 | font_tom_thumb_6px.h | tom-thumb, public domain (robey.lag.net) |
| 1 | font_TinyUnicode_8px.h | TinyUnicode, public domain (IT-Studio-Rech/bdf-fonts) |
| 2 | console_font_6x8.h | "courtesy of" idispatch/raster-fonts; **no licence stated** |
| 3 | c64esque_9px.h | c64esque, public domain (Nimble Beasts Collective); glyphs changed by @dedehai |
| 4 | font_5x12.h | from 6x13.bdf, public domain (IT-Studio-Rech/bdf-fonts); changed by @dedehai |

The font manager that reads them (`wled_font.*`) is WLED's (Damian
Schneider, EUPL-1.2), with font files on the file system left out.
