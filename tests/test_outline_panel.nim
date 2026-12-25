## Outline sidebar tests.

import std/sequtils
import uirelays/[screen, coords]
import uirelays/input
import ../src/ui/outline_panel
import ../src/services/lsp_client
import ../src/core/types

type TextRec = tuple[x, y: int; text: string]

var drawn: seq[TextRec] = @[]

fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
    Font(1),
  openFontFace: nil,
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 12, descent: 4, lineHeight: 16),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * 8, h: 16),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: screen.Color): TextExtent =
    drawn.add((x, y, text))
    TextExtent(w: text.len * 8, h: 16))

drawRelays = DrawRelays(
  fillRect: proc (r: coords.Rect; color: screen.Color) = discard,
  drawLine: proc (x1, y1, x2, y2: int; color: screen.Color) = discard,
  drawPoint: proc (x, y: int; color: screen.Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: coords.Rect) = discard)

windowRelays.saveState = proc () = discard
windowRelays.restoreState = proc () = discard
windowRelays.setClipRect = proc (r: coords.Rect) = discard

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var m: FontMetrics
let font = openFont("", 13, m)
const Bounds = rect(0, 32, 260, 300)

check(symbolKindLabel(12) == "Function", "function kind label")
check(symbolKindLabel(5) == "Class", "class kind label")
check(symbolKindLabel(99) == "Symbol", "fallback kind label")

proc makeSym(name: string; kind, line, depth: int): LSPSymbol =
  LSPSymbol(name: name, kind: kind, range: LSPRange(
    start: LSPPosition(line: line, character: 2),
    `end`: LSPPosition(line: line + 2, character: 0)), depth: depth)

block:
  let panel = newOutlinePanel()
  check(panel.selectedIndex == -1, "empty panel starts with no selection")
  panel.render(Bounds, font)
  check(drawn.anyIt(it.text == "No file open"), "empty message rendered")
  drawn.setLen 0

  var jumpedLine = -1
  var jumpedCol = -1
  panel.onJump = proc(line, col: int) = jumpedLine = line; jumpedCol = col

  panel.setSymbols("/tmp/a.nim", @[
    makeSym("Foo", 5, 0, 0),
    makeSym("bar", 6, 4, 1),
    makeSym("baz", 12, 10, 1)
  ])
  check(panel.selectedIndex == 0, "first symbol auto-selected on new path")
  panel.render(Bounds, font)
  check(drawn.anyIt(it.text == "Foo") and drawn.anyIt(it.text == "bar") and
        drawn.anyIt(it.text == "Method"), "symbols and kind labels rendered")
  check(drawn.anyIt(it.text == "5"), "1-based line number rendered")

  discard panel.handleKey(Event(kind: KeyDownEvent, key: KeyDown))
  check(panel.selectedIndex == 1, "KeyDown moves selection down")
  discard panel.handleKey(Event(kind: KeyDownEvent, key: KeyEnter))
  check(jumpedLine == 4 and jumpedCol == 2, "Enter jumps to selected symbol position")

  discard panel.handleKey(Event(kind: KeyDownEvent, key: KeyEnd))
  check(panel.selectedIndex == 2, "KeyEnd selects last symbol")
  discard panel.handleKey(Event(kind: KeyDownEvent, key: KeyHome))
  check(panel.selectedIndex == 0, "KeyHome selects first symbol")
  discard panel.handleKey(Event(kind: KeyDownEvent, key: KeyUp))
  check(panel.selectedIndex == 0, "KeyUp clamps at first symbol")

  # Second row is depth 1 -> row 1 starts at bounds.y + HeaderHeight + RowHeight
  let clickY = Bounds.y + 30 + 22 + 5
  check(panel.handleMouse(Event(kind: MouseDownEvent, x: 40, y: clickY), Bounds),
        "mouse down on row handled")
  check(panel.selectedIndex == 1 and jumpedLine == 4, "clicking row jumps to its symbol")

  var refreshed = false
  panel.onRefresh = proc() = refreshed = true
  discard panel.handleMouse(Event(kind: MouseDownEvent, x: panel.refreshBounds.x + 5,
                                  y: panel.refreshBounds.y + 5), Bounds)
  check(refreshed, "refresh button triggers refresh callback")

block:
  let panel = newOutlinePanel()
  var syms: seq[LSPSymbol] = @[]
  for i in 0 ..< 40:
    syms.add(makeSym("sym" & $i, 12, i * 2, 0))
  panel.setSymbols("/tmp/big.nim", syms)
  panel.visibleRows = 5
  for i in 0 ..< 5:
    discard panel.handleMouse(Event(kind: MouseWheelEvent, y: -10), Bounds)
  check(panel.scrollTop == 35, "wheel scroll clamps to max offset, got " & $panel.scrollTop)

echo "All outline panel tests passed!"
