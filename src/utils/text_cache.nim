## Relay-level cache for text measurement. Wraps `fontRelays.measureText` so
## repeated width queries skip CoreText/GDI line shaping. Drawing is left to the
## driver's native `drawText` so glyphs are rasterized directly at full backing
## scale (caching 1x `renderText` bitmaps blurs text on Retina displays).
## Pure drift-side runtime wrapper: no changes to uirelays files are needed.

import std/tables
import uirelays/screen

const MaxMeasureEntries = 65536

var
  installed = false
  origMeasure: proc (f: Font; text: string): TextExtent {.nimcall.}
  origCloseFont: proc (f: Font) {.nimcall.}
  measureCache: Table[tuple[f: int, s: string], TextExtent]

proc cachedCloseFont(f: Font) {.nimcall.} =
  measureCache.clear()
  origCloseFont(f)

proc cachedMeasure(f: Font; text: string): TextExtent {.nimcall.} =
  if text.len == 0:
    return TextExtent(w: 0, h: 0)
  let key = (f.int, text)
  if measureCache.hasKey(key):
    return measureCache[key]
  result = origMeasure(f, text)
  if measureCache.len >= MaxMeasureEntries:
    measureCache.clear()
  measureCache[key] = result

proc installTextCache*() =
  if installed or fontRelays.measureText == nil:
    return
  installed = true
  origMeasure = fontRelays.measureText
  origCloseFont = fontRelays.closeFont
  fontRelays.measureText = cachedMeasure
  fontRelays.closeFont = cachedCloseFont
