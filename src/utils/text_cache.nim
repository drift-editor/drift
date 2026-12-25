## Relay-level caches for text measurement and drawing. Wraps `fontRelays` so
## repeated measure/draw calls skip CoreText/GDI line shaping and rasterization.
## Pure drift-side runtime wrapper: no changes to uirelays files are needed.

import std/tables
import uirelays/[coords, screen]

type CachedBitmap = ref object
  w, h: int
  pixels: seq[uint32]

const
  MaxMeasureEntries = 65536
  MaxBitmapEntries = 16384
  MaxBitmapPixels = 32_000_000  # ~128 MB of premultiplied pixels hard cap

var
  installed = false
  origMeasure: proc (f: Font; text: string): TextExtent {.nimcall.}
  origDrawText: proc (f: Font; x, y: int; text: string;
                      fg, bg: Color): TextExtent {.nimcall.}
  origCloseFont: proc (f: Font) {.nimcall.}
  origRenderText: proc (f: Font; text: string; fg: Color;
                        pixels: var seq[uint32]): TextExtent {.nimcall.}
  origGetMetrics: proc (f: Font): FontMetrics {.nimcall.}

  measureCache: Table[tuple[f: int, s: string], TextExtent]
  lineHeightCache: Table[int, int]
  bitmapCache: Table[tuple[f: int, c: uint32, s: string], CachedBitmap]
  bitmapPixelsTotal = 0

proc packColor(c: Color): uint32 =
  (uint32(c.r) shl 24) or (uint32(c.g) shl 16) or (uint32(c.b) shl 8) or uint32(c.a)

proc clearCaches() =
  measureCache.clear()
  lineHeightCache.clear()
  bitmapCache.clear()
  bitmapPixelsTotal = 0

proc cachedCloseFont(f: Font) {.nimcall.} =
  clearCaches()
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

proc lineHeightFor(f: Font): int =
  if lineHeightCache.hasKey(f.int):
    return lineHeightCache[f.int]
  let lh = max(1, origGetMetrics(f).lineHeight)
  lineHeightCache[f.int] = lh
  result = lh

proc bitmapFor(f: Font; text: string; fg: Color; ckey: uint32): CachedBitmap =
  let key = (f.int, ckey, text)
  if bitmapCache.hasKey(key):
    return bitmapCache[key]
  var pixels: seq[uint32]
  let ext = origRenderText(f, text, fg, pixels)
  if ext.w <= 0 or ext.h <= 0 or pixels.len != ext.w * ext.h:
    return nil
  result = CachedBitmap(w: ext.w, h: ext.h, pixels: move(pixels))
  if bitmapCache.len >= MaxBitmapEntries or
     bitmapPixelsTotal + result.pixels.len > MaxBitmapPixels:
    clearCaches()
  bitmapCache[key] = result
  bitmapPixelsTotal += result.pixels.len

proc cachedDrawText(f: Font; x, y: int; text: string;
                    fg, bg: Color): TextExtent {.nimcall.} =
  if text.len == 0:
    return TextExtent(w: 0, h: 0)
  if origRenderText == nil or drawRelays.blitRGBA == nil:
    return origDrawText(f, x, y, text, fg, bg)

  let lh = lineHeightFor(f)
  let size = cachedMeasure(f, text)
  if size.w <= 0:
    return origDrawText(f, x, y, text, fg, bg)

  let bmp = bitmapFor(f, text, fg, packColor(fg))
  if bmp == nil:
    return origDrawText(f, x, y, text, fg, bg)

  if bg.a > 0:
    drawRelays.fillRect(rect(x, y, size.w, lh), bg)

  let dst = rect(x, y, bmp.w, bmp.h)
  if blitRGBA(cast[ptr UncheckedArray[uint32]](addr bmp.pixels[0]),
              bmp.w, bmp.h, dst, RGBAFormat.argbPremultiplied):
    return TextExtent(w: size.w, h: lh)
  result = origDrawText(f, x, y, text, fg, bg)

proc installTextCache*() =
  if installed or fontRelays.renderText == nil or
     drawRelays.blitRGBA == nil:
    return
  installed = true
  origMeasure = fontRelays.measureText
  origDrawText = fontRelays.drawText
  origCloseFont = fontRelays.closeFont
  origRenderText = fontRelays.renderText
  origGetMetrics = fontRelays.getFontMetrics
  fontRelays.measureText = cachedMeasure
  fontRelays.drawText = cachedDrawText
  fontRelays.closeFont = cachedCloseFont
