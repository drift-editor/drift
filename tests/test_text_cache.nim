## Relay-level text measurement cache tests.

import uirelays/screen
import ../src/utils/text_cache

var
  rawMeasureCalls = 0
  rawDrawCalls = 0
  rawCloseCalls = 0

proc mockCloseFont(f: Font) {.nimcall.} =
  inc rawCloseCalls

proc mockMeasure(f: Font; text: string): TextExtent {.nimcall.} =
  inc rawMeasureCalls
  TextExtent(w: text.len * 8, h: 16)

proc mockDraw(f: Font; x, y: int; text: string; fg, bg: Color): TextExtent {.nimcall.} =
  inc rawDrawCalls
  TextExtent(w: text.len * 8, h: 16)

fontRelays = FontRelays(
  closeFont: mockCloseFont,
  measureText: mockMeasure,
  drawText: mockDraw)

installTextCache()
let f = Font(7)
let fg = color(220, 220, 220, 255)
let bg = color(0, 0, 0, 0)

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

let m1 = measureText(f, "hello")
let m2 = measureText(f, "hello")
check(m1.w == 40 and m2.w == 40, "measure widths correct")
check(rawMeasureCalls == 1, "repeated measureText hits cache, calls=" & $rawMeasureCalls)
discard measureText(f, "different")
check(rawMeasureCalls == 2, "distinct text misses measure cache")

let e = measureText(f, "")
check(e.w == 0 and rawMeasureCalls == 2, "empty text returns zero without calling driver")

# Drawing always delegates straight to the native driver for full-scale sharpness.
discard drawText(f, 10, 20, "hello", fg, bg)
discard drawText(f, 10, 20, "hello", fg, bg)
check(rawDrawCalls == 2, "drawText passes through to native renderer on every call")

# Closing a font flushes cached entries to avoid stale handle reuse.
closeFont(f)
check(rawCloseCalls == 1, "closeFont forwards to original")
discard measureText(f, "hello")
check(rawMeasureCalls == 3, "closeFont flushes measure cache")

echo "All text cache tests passed!"
