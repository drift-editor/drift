## Status bar rendering: LSP status dot and section width hit-testing.
import uirelays/[screen, coords]
import ../src/ui/[statusbar, theme, icons]

type FillRec = tuple[r: Rect; c: Color]
type TextRec = tuple[x, y: int; s: string]
var fills: seq[FillRec] = @[]
var texts: seq[TextRec] = @[]

fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 10, descent: 3, lineHeight: 13)
    Font(1),
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 10, descent: 3, lineHeight: 13),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * 8, h: 13),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: Color): TextExtent =
    texts.add((x, y, text))
    TextExtent(w: text.len * 8, h: 13))
drawRelays = DrawRelays(
  fillRect: proc (r: Rect; color: Color) = fills.add((r, color)),
  drawLine: proc (x1, y1, x2, y2: int; color: Color) = discard,
  drawPoint: proc (x, y: int; color: Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: Rect) = discard)

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var m: FontMetrics
let font = openFont("", 12, m)
let bar = newStatusBar()
bar.rightSections = @["LSP: minlsp", "DBG: off", "AI"]
bar.rightIcons = @[iiNone, iiNone, iiNone]
bar.rightColors = @[color(0,0,0,0), color(0,0,0,0), color(0,0,0,0)]
bar.lspIndex = 0
bar.lspStatusColor = currentTheme.getColor(tcSuccess)
let bounds = rect(0, 0, 400, StatusBarHeight)
let lspTextW = "LSP: minlsp".len * 8
let expectedW = lspTextW + SectionPadding * 2 + StatusDotGap + StatusDotRadius * 2 + 1
check(bar.rightSectionWidth(font, 0) == expectedW,
      "LSP section width includes the status dot")
bar.render(font, bounds)
var lspTextX = -1
for t in texts:
  if t.s == "LSP: minlsp": lspTextX = t.x
check(lspTextX >= 0, "LSP name is still drawn")
let green = currentTheme.getColor(tcSuccess)
var dotFills: seq[FillRec] = @[]
for f in fills:
  if f.c == green: dotFills.add(f)
check(dotFills.len == 9, "status dot is rendered as a filled circle")
var dotMinX = high(int)
var dotMaxX = low(int)
var dotMinY = high(int)
var dotMaxY = low(int)
for f in dotFills:
  dotMinX = min(dotMinX, f.r.x)
  dotMaxX = max(dotMaxX, f.r.x + f.r.w)
  dotMinY = min(dotMinY, f.r.y)
  dotMaxY = max(dotMaxY, f.r.y + f.r.h)
check(dotMinX >= lspTextX + lspTextW + StatusDotGap,
      "dot is positioned after the LSP name")
check(dotMaxX - dotMinX == StatusDotRadius * 2 + 1 and
      dotMaxY - dotMinY == StatusDotRadius * 2 + 1,
      "dot has the expected circle diameter")

# Yellow state uses warning color; transparent color means no dot.
bar.lspStatusColor = currentTheme.getColor(tcWarning)
fills.setLen(0)
bar.render(font, bounds)
let yellow = currentTheme.getColor(tcWarning)
var yellowFills = 0
for f in fills:
  if f.c == yellow: inc yellowFills
check(yellowFills == 9, "matching pair works for warning/yellow dot")
bar.lspStatusColor = color(0, 0, 0, 0)
check(bar.rightSectionWidth(font, 0) == lspTextW + SectionPadding * 2,
      "no dot width when status color is transparent")

# Compact icon-only sections reserve a fixed square-ish click target.
let compactBar = newStatusBar()
compactBar.rightSections = @["AI", ""]
compactBar.rightIcons = @[iiSparkle, iiTerminal]
compactBar.rightColors = @[color(0, 0, 0, 0), color(0, 0, 0, 0)]
compactBar.rightCompact = @[false, true]
check(compactBar.rightSectionWidth(font, 1) == 16 + SectionPadding * 2,
      "compact icon section width is independent of text")
texts.setLen(0)
compactBar.render(font, bounds)
check(compactBar.rightSectionBounds.len == 2 and
      compactBar.rightSectionBounds[1].w == 16 + SectionPadding * 2,
      "compact section bounds match its hit-test width")
let compactRight = compactBar.rightSectionBounds[1]
check(compactRight.x + compactRight.w == bounds.x + bounds.w,
      "rightmost compact section stays inside the status bar")
check(compactRight.x + (compactRight.w - 16) div 2 + 16 <=
      bounds.x + bounds.w - SectionPadding,
      "compact terminal icon keeps a right edge margin inside the window")
var drewEmptyCompactText = false
for t in texts:
  if t.s.len == 0:
    drewEmptyCompactText = true
check(not drewEmptyCompactText, "compact icon section draws no text")

echo "All status bar tests passed!"
