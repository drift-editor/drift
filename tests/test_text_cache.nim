## Relay-level text measurement and bitmap drawing cache tests.

import uirelays/[screen, coords]
import ../src/utils/text_cache

var
  rawMeasureCalls = 0
  rawDrawCalls = 0
  rawRenderCalls = 0
  rawCloseCalls = 0
  blitCalls = 0
  fillCalls = 0

proc mockOpenFont(path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font {.nimcall.} =
  metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
  Font(7)

proc mockCloseFont(f: Font) {.nimcall.} =
  inc rawCloseCalls

proc mockGetMetrics(f: Font): FontMetrics {.nimcall.} =
  FontMetrics(ascent: 12, descent: 4, lineHeight: 16)

proc mockMeasure(f: Font; text: string): TextExtent {.nimcall.} =
  inc rawMeasureCalls
  TextExtent(w: text.len * 8, h: 16)

proc mockDraw(f: Font; x, y: int; text: string; fg, bg: Color): TextExtent {.nimcall.} =
  inc rawDrawCalls
  TextExtent(w: text.len * 8, h: 16)

proc mockRenderText(f: Font; text: string; fg: Color;
                    pixels: var seq[uint32]): TextExtent {.nimcall.} =
  inc rawRenderCalls
  let w = max(1, text.len * 8)
  let h = 16
  pixels.setLen(w * h)
  for i in 0 ..< pixels.len:
    pixels[i] = 0xFFFFFFFF'u32
  TextExtent(w: w, h: h)

proc mockFillRect(r: Rect; color: Color) {.nimcall.} =
  inc fillCalls

proc mockBlitRGBA(pixels: ptr UncheckedArray[uint32]; w, h: int; dst: Rect;
                  format: RGBAFormat): bool {.nimcall.} =
  inc blitCalls
  doAssert pixels != nil and w > 0 and h > 0
  doAssert format == RGBAFormat.argbPremultiplied
  true

fontRelays = FontRelays(
  openFont: mockOpenFont,
  openFontFace: nil,
  closeFont: mockCloseFont,
  getFontMetrics: mockGetMetrics,
  measureText: mockMeasure,
  drawText: mockDraw,
  renderText: mockRenderText)

drawRelays = DrawRelays(
  fillRect: mockFillRect,
  drawLine: nil, drawPoint: nil,
  loadImage: nil, freeImage: nil, drawImage: nil,
  blitRGBA: mockBlitRGBA)

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

installTextCache()
let f = Font(7)
let fg = color(220, 220, 220, 255)
let bg = color(0, 0, 0, 0)

# Measurement caches per (font, text).
let m1 = measureText(f, "hello")
let m2 = measureText(f, "hello")
check(m1.w == 40 and m2.w == 40, "measure widths correct")
check(rawMeasureCalls == 1, "repeated measureText hits cache, calls=" & $rawMeasureCalls)
discard measureText(f, "different")
check(rawMeasureCalls == 2, "distinct text misses measure cache")

# Drawing renders bitmap once and blits on subsequent frames.
let d1 = drawText(f, 10, 20, "hello", fg, bg)
check(d1.w == 40 and d1.h == 16, "drawText extent matches")
let d2 = drawText(f, 10, 20, "hello", fg, bg)
check(rawRenderCalls == 1, "bitmap rendered only once for repeated text")
check(blitCalls == 2, "draws served via blitRGBA")
check(rawDrawCalls == 0, "slow path drawText avoided on cache hit")

# Different foreground color is a separate cache entry (never wrong color).
let fg2 = color(255, 0, 0, 255)
discard drawText(f, 10, 20, "hello", fg2, bg)
check(rawRenderCalls == 2, "color change renders new bitmap")

# Opaque background rect painted before text blit.
let bgSolid = color(30, 30, 30, 255)
fillCalls = 0
discard drawText(f, 10, 20, "hello", fg, bgSolid)
check(fillCalls == 1, "non-transparent bg fills rect")

# Empty string matches no-op draw behavior.
let e = drawText(f, 0, 0, "", fg, bg)
check(e.w == 0 and rawDrawCalls == 0, "empty text draw returns zero extent")

# Closing a font flushes cached entries to avoid stale handle reuse.
closeFont(f)
check(rawCloseCalls == 1, "closeFont forwards to original")
discard measureText(f, "hello")
check(rawMeasureCalls == 3, "closeFont flushes measure cache")

echo "All text cache tests passed!"
