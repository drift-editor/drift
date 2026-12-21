## AI chat UI render / model-picker state tests.
import std/[strutils, sequtils]
import uirelays/[screen, coords]
import uirelays/input
import ../src/ui/[ai_panel, model_select_dialog, theme]

type
  FillRec = tuple[r: Rect; c: Color]
  TextRec = tuple[f: Font; x, y: int; text: string]

var fills: seq[FillRec] = @[]
var drawn: seq[TextRec] = @[]
var clipRects: seq[Rect] = @[]
var restoreCount = 0

fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
    if FontStyle.bold in style: Font(2) else: Font(1),
  openFontFace: nil,
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 12, descent: 4, lineHeight: 16),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * 8, h: 16),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: Color): TextExtent =
    drawn.add((f, x, y, text))
    TextExtent(w: text.len * 8, h: 16))

drawRelays = DrawRelays(
  fillRect: proc (r: Rect; color: Color) = fills.add((r, color)),
  drawLine: proc (x1, y1, x2, y2: int; color: Color) = discard,
  drawPoint: proc (x, y: int; color: Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: Rect) = discard)

windowRelays.setClipRect = proc (r: Rect) = clipRects.add(r)
windowRelays.restoreState = proc () = inc restoreCount

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var m: FontMetrics
let font = openFont("", 13, m)

proc sameRect(a, b: Rect): bool =
  a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h

# --- header uses bold title and fits a truncated subtitle ------------------
block:
  let panel = newAIPanel("Ask AI...")
  panel.subtitle = "Built-in — DeepSeek / deepseek-v4-flash"
  const Bounds = rect(0, 0, 280, 400)
  panel.render(font, Bounds)
  var titleRec, subtitleRec: TextRec
  var foundTitle = false
  var foundSubtitle = false
  for rec in drawn:
    if rec.text == "AI Chat":
      titleRec = rec
      foundTitle = true
    elif rec.y == 8 and rec.text.len > 0 and rec.x > 12 and
         rec.text != "AI Chat":
      subtitleRec = rec
      foundSubtitle = true
  check(foundTitle, "header title is drawn")
  check(titleRec.f == Font(2), "header title uses the bold font")
  check(foundSubtitle, "header subtitle is drawn instead of being dropped")
  check(subtitleRec.text.endsWith("…"), "long subtitle is truncated with ellipsis")
  check(subtitleRec.x + subtitleRec.text.len * 8 <= 280 - 28 - 8 - 8,
        "subtitle ends before the header agent button")

# --- input area and inset field have different backgrounds ----------------
block:
  fills.setLen 0
  let panel = newAIPanel("Ask AI...")
  const Bounds = rect(0, 0, 280, 400)
  panel.render(font, Bounds)
  let surface = currentTheme.getColor(tcSurface)
  let background = currentTheme.getColor(tcBackground)
  var areaOk = false
  var fieldOk = false
  let areaRect = rect(0, 400 - 96, 280, 96)
  let fieldRect = rect(8, 400 - 96 + 24 + 6, 280 - 16, 96 - 24 - 12)
  for fill in fills:
    if sameRect(fill.r, areaRect) and fill.c == surface: areaOk = true
    if sameRect(fill.r, fieldRect) and fill.c == background: fieldOk = true
  check(areaOk, "input area uses the panel surface color")
  check(fieldOk, "inset input field uses the background color")

# --- model picker opens on the active model/preset -------------------------
block:
  var dlg = newModelSelectDialog(font)
  dlg.lightProvider = "deepseek"
  dlg.lightModel = "deepseek-v4-flash"
  dlg.heavyProvider = "deepseek"
  dlg.heavyModel = "deepseek-v4-pro"
  var models: seq[tuple[providerId, model, label: string]] = @[
    ("deepseek", "deepseek-v4-flash", "DeepSeek V4 Flash"),
    ("deepseek", "deepseek-v4-pro", "DeepSeek V4 Pro"),
    ("openai", "gpt-4.1", "GPT-4.1")
  ]
  dlg.setModels(models)
  dlg.show("auto", "deepseek", "deepseek-v4-flash")
  check(dlg.selectedIndex == 0, "auto preset selects the Auto item")
  dlg.show("lightweight", "deepseek", "deepseek-v4-flash")
  check(dlg.selectedIndex == 1, "lightweight preset selects the light model")
  dlg.show("heavyweight", "deepseek", "deepseek-v4-pro")
  check(dlg.selectedIndex == 2, "heavyweight preset selects the heavy model")

  # Selecting a model below the fold scrolls the list to keep it visible.
  var many: seq[tuple[providerId, model, label: string]] = @[]
  for i in 0 ..< 20:
    many.add(("p", "m" & $i, "Model " & $i))
  dlg.setModels(many)
  dlg.show("heavyweight", "p", "m18")
  check(dlg.selectedIndex == 19, "model at index 18 + Auto item is selected")
  check(dlg.scrollOffset > 0, "list scrolls to show the selected model")

# --- shared composer text layout model ------------------------------------
block:
  # Each CJK rune is 3 bytes * 8px = 24px; maxW 64 fits two runes per line.
  let text = "你好世界你好世界"
  let layout = layoutText(text, font, 64)
  check(layout.lines.len == 4, "CJK text hard-breaks on rune boundaries")
  check(layout.lines[0].text == "你好", "first CJK visual line")
  check(layout.lines[1].text == "世界", "second CJK visual line")
  check(layout.lines.mapIt(it.text).join("") == text, "layout preserves all text")
  for i, line in layout.lines:
    check(line.startByte == i * 6 and line.endByte == (i + 1) * 6,
          "hard-broken line carries exact byte range")
  let startPos = caretVisualPos(layout, 6, font)
  check(startPos.line == 1 and startPos.x == 0,
        "caret at a shared hard-break boundary belongs to the next line")
  let endPos = caretVisualPos(layout, text.len, font)
  check(endPos.line == 3 and endPos.x == 48, "caret at end of CJK text")
  let cjkSpans = selectionSpans(layout, 0, text.len, font)
  check(cjkSpans.len == 4, "selection spans cover every CJK line")
  for span in cjkSpans:
    check(span.x == 0 and span.w == 48, "CJK selection span width")
  check(selectionSpans(layout, 0, 8, font).len == 2,
        "selection end inside a line maps to byte offsets")

  # Word wrapping keeps byte offsets aligned with rendered text.
  let wrapped = layoutText("hello world foo", font, 100)
  check(wrapped.lines.len == 2, "text wraps at spaces")
  check(wrapped.lines[0].text == "hello world" and wrapped.lines[0].startByte == 0 and
        wrapped.lines[0].endByte == 11, "first wrapped line range")
  check(wrapped.lines[1].text == "foo" and wrapped.lines[1].startByte == 12 and
        wrapped.lines[1].endByte == 15, "second wrapped line range")
  let wrapEnd = caretVisualPos(wrapped, 11, font)
  check(wrapEnd.line == 0 and wrapEnd.x == 88, "caret before wrap space stays on first line")
  let wrapNext = caretVisualPos(wrapped, 12, font)
  check(wrapNext.line == 1 and wrapNext.x == 0, "caret after wrap space starts next line")
  let spans = selectionSpans(wrapped, 2, 14, font)
  check(spans.len == 2, "selection spanning a wrap produces two spans")
  check(spans[0].line == 0 and spans[0].x == 16 and spans[0].w == 72,
        "selection span on first wrapped line")
  check(spans[1].line == 1 and spans[1].x == 0 and spans[1].w == 16,
        "selection span on second wrapped line")

  # Mouse hit-testing uses the same layout.
  check(posFromPoint(wrapped, font, 40, 0, 16, 0) == 5, "point maps to byte offset")
  check(posFromPoint(wrapped, font, 0, 20, 16, 0) == 12,
        "point on second visual line maps to wrapped line start")
  check(posFromPoint(wrapped, font, 999, 20, 16, 0) == 15,
        "point past line end clamps to line end")
  check(posFromPoint(wrapped, font, 999, -100, 16, 0) == 11,
        "point above the field clamps to first line end")

  # Word bounds for double-click selection.
  let (ws, we) = wordBoundsAt("hello world", 8)
  check(ws == 6 and we == 11, "word bounds under caret")
  let (cs, ce) = wordBoundsAt("你好 世界", 1)
  check(cs == 0 and ce == 6, "word bounds treat CJK run as word")

# --- composer auto-grows and clips content (#55) ----------------------------
block:
  fills.setLen 0; drawn.setLen 0; clipRects.setLen 0; restoreCount = 0
  let panel = newAIPanel("Ask AI...")
  panel.inputText = "one\ntwo\nthree\nfour\nfive"
  panel.cursorPos = panel.inputText.len
  panel.focused = true
  panel.cursorVisible = true
  const Bounds = rect(0, 0, 300, 400)
  panel.render(font, Bounds)
  check(panel.composerHeight > InputHeight, "composer grows for five lines")
  let area = panel.inputAreaBounds(Bounds)
  let field = panel.inputFieldBounds(Bounds)
  check(area.h == panel.composerHeight, "input area height matches composer height")
  check(field.h == panel.composerHeight - 36, "input field grows with composer")
  var areaOk = false
  var fieldOk = false
  for fill in fills:
    if sameRect(fill.r, area) and fill.c == currentTheme.getColor(tcSurface):
      areaOk = true
    if sameRect(fill.r, field) and fill.c == currentTheme.getColor(tcBackground):
      fieldOk = true
  check(areaOk and fieldOk, "grown composer area and field rects are rendered")
  let innerClip = rect(field.x + 1, field.y + 1, field.w - 2, field.h - 2)
  var clipFound = false
  for r in clipRects:
    if sameRect(r, innerClip): clipFound = true
  check(clipFound, "composer text is clipped to the input field")
  check(restoreCount >= 2, "clip state restored after messages and composer")
  var lineYs: seq[int]
  for rec in drawn:
    if rec.x == field.x + 8 and rec.text in ["one", "two", "three", "four", "five"]:
      lineYs.add(rec.y)
  check(lineYs.len == 5, "all five lines drawn when auto-grown")
  for y in lineYs:
    check(y >= field.y and y + 16 <= field.y + field.h, "line draws inside field bounds")
  check(lineYs[0] == field.y + 8, "first line uses top padding")

# --- tall composer caps height and scrolls with the caret (#55) -------------
block:
  fills.setLen 0; drawn.setLen 0; clipRects.setLen 0
  let p2 = newAIPanel("Ask AI...")
  var longText = ""
  for i in 1..20:
    if i > 1: longText.add("\n")
    longText.add("line" & $i)
  p2.inputText = longText
  p2.cursorPos = longText.len
  p2.focused = true
  const Bounds = rect(0, 0, 300, 400)
  p2.render(font, Bounds)
  check(p2.composerHeight == MaxInputHeight, "composer height is capped")
  check(p2.inputScrollTop > 0, "internal scroll follows caret")
  let field2 = p2.inputFieldBounds(Bounds)
  let visible = (MaxInputHeight - 52) div 16
  check(visible == 11, "expected visible composer line count")
  check(p2.inputScrollTop == 20 - visible, "scroll offset clamps to bottom")
  var visibleLines: seq[string] = @[]
  for rec in drawn:
    if rec.x == field2.x + 8 and rec.text.startsWith("line"):
      visibleLines.add(rec.text)
      check(rec.y >= field2.y + 1 and rec.y + 16 <= field2.y + field2.h - 1,
            "visible composer line stays inside clipped field")
  check(visibleLines.len == visible, "only visible composer lines are drawn")
  check(visibleLines[0] == "line10" and visibleLines[^1] == "line20",
        "visible window follows caret at end")

  # Moving the caret back up scrolls the composer back to the top.
  for i in 0 ..< 20:
    discard p2.handleKey(Event(kind: KeyDownEvent, key: KeyUp, mods: {}))
  p2.render(font, Bounds)
  check(p2.inputScrollTop == 0, "internal scroll returns to top with caret")

# --- vertical/line navigation on wrapped text (#55) -------------------------
block:
  let p = newAIPanel()
  p.focused = true
  const Bounds = rect(0, 0, 300, 400)
  p.inputText = "0123456789\nabcdefghij"
  p.cursorPos = 5
  p.render(font, Bounds)
  discard p.handleKey(Event(kind: KeyDownEvent, key: KeyDown, mods: {}))
  check(p.cursorPos == 16, "Down preserves the x column on the next line")
  discard p.handleKey(Event(kind: KeyDownEvent, key: KeyUp, mods: {}))
  check(p.cursorPos == 5, "Up returns to the same column")

  # 40 chars at 8px wrap at 236px (300 - margins/gutter) into 29 + 11.
  p.inputText = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  p.cursorPos = 0
  p.render(font, Bounds)
  discard p.handleKey(Event(kind: KeyDownEvent, key: KeyDown, mods: {}))
  check(p.cursorPos == 29, "Down moves to the second visual line of a wrapped paragraph")
  discard p.handleKey(Event(kind: KeyDownEvent, key: KeyHome, mods: {}))
  check(p.cursorPos == 29, "Home moves to the start of the current wrapped line")
  discard p.handleKey(Event(kind: KeyDownEvent, key: KeyEnd, mods: {}))
  check(p.cursorPos == 40, "End moves to the end of the current wrapped line")

# --- mouse caret placement, drag/double-click selection (#56) ---------------
block:
  let p = newAIPanel("Ask AI...")
  p.inputText = "hello world\nsecond line"
  p.cursorPos = 0
  const Bounds = rect(0, 0, 300, 400)
  p.render(font, Bounds)
  let field = p.inputFieldBounds(Bounds)
  let ox = field.x + 8
  let oy = field.y + 8
  proc clickEvent(x, y: int; clicks = 1): Event =
    Event(kind: MouseDownEvent, x: x, y: y, button: LeftButton, clicks: clicks)

  check(p.handleMouse(clickEvent(ox + 5 * 8, oy + 2), Bounds),
        "mouse down inside composer is handled")
  check(p.focused, "clicking the composer focuses it")
  check(p.cursorPos == 5, "click maps to the caret byte position")
  check(p.isSelectingWithMouse(), "mouse down starts a selection drag")
  discard p.handleMouse(Event(kind: MouseMoveEvent, x: ox + 11 * 8, y: oy + 2), Bounds)
  check(p.selectionStart == 5 and p.selectionEnd == 11, "drag selects a text range")
  check(p.cursorPos == 11, "drag moves caret to drag end")
  p.render(font, Bounds)
  discard p.handleMouse(Event(kind: MouseUpEvent, x: ox + 11 * 8, y: oy + 2,
                              button: LeftButton), Bounds)
  check(not p.isSelectingWithMouse(), "mouse up ends the drag")
  check(p.selectionStart == 5 and p.selectionEnd == 11,
        "selection persists after mouse up")

  # Click on second visual/source line maps to that line's byte range.
  discard p.handleMouse(clickEvent(ox, oy + 16 + 2), Bounds)
  check(p.cursorPos == 12, "click on second line maps to its start")
  discard p.handleMouse(clickEvent(ox + 260, oy + 16 + 2), Bounds)
  check(p.cursorPos == p.inputText.len, "click past line end clamps to line end")

  # Dragging outside the panel clamps to the text boundaries.
  discard p.handleMouse(clickEvent(ox + 2 * 8, oy + 2), Bounds)
  discard p.handleMouse(Event(kind: MouseMoveEvent, x: ox + 500, y: oy + 300), Bounds)
  check(p.selectionStart == 2 and p.selectionEnd == p.inputText.len,
        "drag beyond composer clamps to text end")
  discard p.handleMouse(Event(kind: MouseUpEvent, x: ox + 500, y: oy + 300,
                              button: LeftButton), Bounds)

  # Double-click selects the word under the caret.
  discard p.handleMouse(clickEvent(ox + 8 * 8, oy + 2, clicks = 2), Bounds)
  check(p.selectionStart == 6 and p.selectionEnd == 11,
        "double-click selects the word")
  check(p.cursorPos == 11, "double-click leaves caret at word end")
  check(not p.isSelectingWithMouse(), "double-click does not start a drag")

  # Triple-click selects the source line.
  discard p.handleMouse(clickEvent(ox + 8 * 8, oy + 2, clicks = 3), Bounds)
  check(p.selectionStart == 0 and p.selectionEnd == 11,
        "triple-click selects the line")

  # Context-menu click moves the caret unless it lands inside the selection.
  p.selectionStart = 6; p.selectionEnd = 11; p.cursorPos = 11
  p.prepareInputContextClick(Bounds, ox + 8 * 8, oy + 2)
  check(p.selectionStart == 6 and p.selectionEnd == 11,
        "context click inside selection keeps it")
  p.prepareInputContextClick(Bounds, ox + 2 * 8, oy + 2)
  check(p.cursorPos == 2 and p.selectionStart == p.selectionEnd,
        "context click outside selection moves caret")

# --- wheel scrolls the composer when it overflows (#55) ---------------------
block:
  let p = newAIPanel("Ask AI...")
  var text = ""
  for i in 0 ..< 15:
    if i > 0: text.add("\n")
    text.add("row" & $i)
  p.inputText = text
  p.cursorPos = 0
  const Bounds = rect(0, 0, 300, 400)
  p.render(font, Bounds)
  let field = p.inputFieldBounds(Bounds)
  discard p.handleMouse(Event(kind: MouseMoveEvent, x: field.x + 20,
                              y: field.y + 20), Bounds)
  check(p.hoverInput, "hover is tracked over the composer")
  let msgScroll = p.scrollOffset
  check(p.handleMouse(Event(kind: MouseWheelEvent, y: -1, x: 0), Bounds),
        "wheel over overflowing composer is consumed")
  check(p.inputScrollTop == 3, "wheel scrolls composer lines")
  check(p.scrollOffset == msgScroll, "message list stays put while composer scrolls")
  discard p.handleMouse(Event(kind: MouseWheelEvent, y: 1, x: 0), Bounds)
  check(p.inputScrollTop == 0, "wheel scrolls composer back up")

# --- selection rendering with CJK text stays on layout byte offsets ---------
block:
  let p = newAIPanel("Ask AI...")
  p.inputText = "你好世界"
  p.cursorPos = p.inputText.len
  p.selectionStart = 0
  p.selectionEnd = p.inputText.len
  p.focused = true
  p.cursorVisible = true
  const Bounds = rect(0, 0, 300, 400)
  p.render(font, Bounds)
  check(p.composerHeight == InputHeight, "single CJK line keeps base composer height")

echo "All AI UI tests passed!"
