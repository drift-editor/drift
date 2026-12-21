## Sticky scroll rendering: a long scope header must stay inside its pane.
##
## Through stub relays the way `test_synedit_wrap` does -- no window and no
## driver, and a font whose every byte is 8 pixels wide, so fitting is
## arithmetic. (The stub measures bytes, ellipsis included, which is fine:
## it still exercises the rune-boundary cut and the width budget.)
import std/[strutils, sequtils, unicode]
import uirelays/[screen, coords, input]
import ../src/editor/sticky_scroll

const
  GlyphW = 8
  Ellipsis = "\xE2\x80\xA6"

var drawn: seq[tuple[x, y: int, text: string]] = @[]
var fills: seq[Rect] = @[]
var clipRects: seq[Rect] = @[]
var saveCalls = 0
var restoreCalls = 0

fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
    Font(1),
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 12, descent: 4, lineHeight: 16),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * GlyphW, h: 16),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: Color): TextExtent =
    if text.len > 0:
      drawn.add (x, y, text)
    TextExtent(w: text.len * GlyphW, h: 16))

drawRelays = DrawRelays(
  fillRect: proc (r: Rect; c: Color) = fills.add(r),
  drawLine: proc (x1, y1, x2, y2: int; c: Color) = discard,
  drawPoint: proc (x, y: int; c: Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: Rect) = discard)

windowRelays.saveState = proc () = inc saveCalls
windowRelays.restoreState = proc () = inc restoreCalls
windowRelays.setClipRect = proc (r: Rect) = clipRects.add(r)

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var m: FontMetrics
let font = openFont("", 16, m)

# --- fitting: short headers are untouched ----------------------------------
check(fitStickyText(font, "proc short()", 200) == "proc short()",
      "a header that fits is drawn verbatim")

# --- fitting: long headers are cut with an ellipsis -------------------------
block:
  let long = "proc veryLongSignature(a, b: int): int"
  let shown = fitStickyText(font, long, 64)
  check(shown.endsWith("…"), "overlong header ends with an ellipsis")
  check(shown.len < long.len, "overlong header is shortened")
  check(measureText(font, shown).w <= 64, "shortened header fits the width")
  check(shown.startsWith("proc"), "shortened header keeps the leading text")

# --- fitting: no room at all yields nothing rather than overflowing --------
check(fitStickyText(font, "proc foo()", 0) == "", "zero width yields empty")
check(fitStickyText(font, "proc foo()", -8) == "", "negative width yields empty")
check(fitStickyText(font, "proc foo()", 16) == "",
      "width smaller than the ellipsis yields empty")
check(fitStickyText(font, "proc foo()", 24) == "…",
      "width of only the ellipsis yields the ellipsis")

# --- fitting: cut lands on a UTF-8 rune boundary ----------------------------
block:
  let shown = fitStickyText(font, "abc\xC3\xA9def", 48)
  check(shown == "abc…", "multi-byte rune is not split, got: " & shown)
  check(validateUtf8(shown) == -1, "result is valid UTF-8")

# --- rendering: rows are clipped to the pane and stay clear of the scrollbar
block:
  drawn.setLen 0
  fills.setLen 0
  clipRects.setLen 0
  saveCalls = 0
  restoreCalls = 0
  let bounds = rect(10, 20, 200, 100)
  let pad = color(0, 0, 0, 0)
  let sticky = @[StickyLine(line: 4,
                 text: "proc " & repeat("a", 60) & "(x: int)")]
  drawStickyScroll(font, bounds, gutterW = 20, rightInset = 4 + 14,
                   showLineNumbers = true, sticky, pad, pad, pad, pad)
  check(saveCalls == 1 and restoreCalls == 1,
        "sticky rows save and restore drawing state")
  check(clipRects.len == 1 and clipRects[0] == rect(10, 20, 200, 16),
        "sticky rows clip to the pane bounds")
  let textX = bounds.x + 20 + 4
  let rightLimit = bounds.x + bounds.w - 18
  var text = ""
  for d in drawn:
    if d.x >= textX and d.y == bounds.y + 2:
      text.add d.text
      check(d.x + d.text.len * GlyphW <= rightLimit,
            "sticky token stays inside the pane's text area")
  check(text.endsWith("…"), "long header is ellipsized, got: " & text)
  check(text.startsWith("proc"), "long header keeps its start")
  check(text.len * GlyphW <= rightLimit - textX,
        "rendered sticky line fits the text area")
  check(drawn.anyIt(it.text == "5" and it.x == bounds.x + 2),
        "line number is still drawn in the gutter")

# --- rendering: rows are also capped by the pane's height -------------------
block:
  drawn.setLen 0
  fills.setLen 0
  clipRects.setLen 0
  let bounds = rect(0, 0, 200, 40)   # two 16px rows
  let pad = color(0, 0, 0, 0)
  let sticky = @[StickyLine(line: 0, text: "proc one()"),
                 StickyLine(line: 1, text: "proc two()"),
                 StickyLine(line: 2, text: "proc three()"),
                 StickyLine(line: 3, text: "proc four()")]
  drawStickyScroll(font, bounds, gutterW = 0, rightInset = 18,
                   showLineNumbers = false, sticky, pad, pad, pad, pad)
  check(clipRects.len == 1 and clipRects[0] == rect(0, 0, 200, 32),
        "clip height follows the rows that fit")
  var rows = 0
  for r in fills:
    if r.h == 16: inc rows
  check(rows == 2, "only two sticky rows are painted, got " & $rows)
  for d in drawn:
    check(d.y < 32, "no sticky text is painted past the pane bottom")

echo "sticky scroll tests passed"
