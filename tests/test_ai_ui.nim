## AI chat UI render / model-picker state tests.
import std/[strutils, sequtils]
import uirelays/[screen, coords]
import uirelays/input
import ../src/ui/[ai_panel, model_select_dialog, theme]
import ../src/utils/md_segments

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
    if f == Font(77): FontMetrics(ascent: 15, descent: 5, lineHeight: 20)
    else: FontMetrics(ascent: 12, descent: 4, lineHeight: 16),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * (if f == Font(77): 10 else: 8), h: (if f == Font(77): 20 else: 16)),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: Color): TextExtent =
    drawn.add((f, x, y, text))
    TextExtent(w: text.len * (if f == Font(77): 10 else: 8), h: (if f == Font(77): 20 else: 16)))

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

  let trailing = layoutText("hello  ", font, 100)
  check(trailing.lines.len == 1 and trailing.lines[0].text == "hello  " and
        trailing.lines[0].endByte == 7, "trailing spaces stay on the last line")
  let trailingCaret = caretVisualPos(trailing, 7, font)
  check(trailingCaret.line == 0 and trailingCaret.x == 56,
        "caret advances past trailing spaces")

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

# --- wheel scrolls message list in the global direction --------------------
block:
  let p = newAIPanel("Ask AI...")
  for i in 0 ..< 20:
    p.messages.add(ChatMessage(role: "assistant", content: "message " & $i))
  const Bounds = rect(0, 0, 300, 400)
  p.scrollOffset = 200
  p.render(font, Bounds)
  let before = p.scrollOffset
  check(before > 0, "message list has a non-zero scroll baseline")
  discard p.handleMouse(Event(kind: MouseWheelEvent, y: -1, x: 50), Bounds)
  check(p.scrollOffset > before, "negative wheel delta scrolls down like other panels")
  let scrolledDown = p.scrollOffset
  discard p.handleMouse(Event(kind: MouseWheelEvent, y: 1, x: 50), Bounds)
  check(p.scrollOffset < scrolledDown, "positive wheel delta scrolls up like other panels")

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

# --- empty conversation stays clean: only a quiet keyboard hint --------------
block:
  fills.setLen 0; drawn.setLen 0; clipRects.setLen 0
  let p = newAIPanel("Ask AI...")
  const Bounds = rect(0, 0, 320, 420)
  p.render(font, Bounds)
  let area = p.messagesAreaBounds(Bounds)
  var hasHint = false
  for rec in drawn:
    check(rec.text != "How can I help?", "empty state has no welcome heading")
    check(not ("Explain the selected code" in rec.text),
          "empty state has no starter prompt cards")
    check(not ("Find and fix a bug" in rec.text),
          "empty state has no starter prompt cards")
    if "Enter to send" in rec.text and "Shift+Enter" in rec.text:
      hasHint = true
      check(rec.y >= area.y + area.h div 2,
            "keyboard hint sits near the bottom of the empty conversation")
      check(rec.y + 16 <= area.y + area.h,
            "keyboard hint stays inside the messages area")
  check(hasHint, "empty state shows the keyboard hint")

  # Clicking the empty conversation must not inject or overwrite composer text.
  discard p.handleMouse(Event(kind: MouseDownEvent,
    x: area.x + area.w div 2, y: area.y + 60, button: LeftButton, clicks: 1), Bounds)
  check(p.inputText.len == 0, "clicking empty conversation leaves composer empty")

  # The hint disappears once a conversation has messages.
  drawn.setLen 0
  p.messages.add(ChatMessage(role: "user", content: "hello"))
  p.invalidateBubbleCache()
  p.render(font, Bounds)
  for rec in drawn:
    check(not ("Enter to send" in rec.text),
          "empty-state hint hidden when messages exist")

# --- removable context chips above the composer (#57) ------------------------
block:
  fills.setLen 0; drawn.setLen 0
  let p = newAIPanel("Ask AI...")
  p.showModelControls = true
  let chips = @[
    ContextChip(kind: "file", label: "main.nim",
                payload: "Current file: /tmp/main.nim", key: "file|/tmp/main.nim"),
    ContextChip(kind: "cursor", label: "Line 12",
                payload: "Cursor at line 12", key: "cursor|12"),
    ContextChip(kind: "selection", label: "Sel 5",
                payload: "Selected text:\n```\nhello\n```", key: "sel|hello"),
  ]
  p.setContextChips(chips)
  const Bounds = rect(0, 0, 320, 420)
  p.render(font, Bounds)
  check(p.contextChipRects.len == 3, "all three context chips fit in one row")
  check(p.composerHeight == InputHeight + 26, "chip row grows the composer area")
  let field = p.inputFieldBounds(Bounds)
  check(field.y + field.h <= Bounds.y + Bounds.h, "field stays inside the panel")
  var chipLabels: seq[string] = @[]
  for rec in drawn:
    if rec.text in ["main.nim", "Line 12", "Sel 5"]:
      chipLabels.add(rec.text)
  check(chipLabels.len == 3, "context chip labels are rendered")
  for r in p.contextChipRects:
    check(r.x >= 8 and r.x + r.w <= 320 - 8, "chip stays inside the panel padding")

  # Closing the selection chip dismisses it and keeps it hidden on re-sync.
  let closeRect = contextChipCloseRect(p.contextChipRects[2])
  check(p.handleMouse(Event(kind: MouseDownEvent,
    x: closeRect.x + closeRect.w div 2, y: closeRect.y + closeRect.h div 2,
    button: LeftButton, clicks: 1), Bounds), "chip close click is consumed")
  check(p.contextChips.len == 2, "closing a chip removes it")
  check(p.contextChips[0].kind == "file" and p.contextChips[1].kind == "cursor",
        "remaining chips keep their order")
  p.setContextChips(chips)
  check(p.contextChips.len == 2, "dismissed context stays hidden on re-sync")
  var changedSelection = chips
  changedSelection[2] = ContextChip(kind: "selection", label: "Sel 9",
    payload: "Selected text:\n```\nhello wor\n```", key: "sel|hello wor")
  p.setContextChips(changedSelection)
  check(p.contextChips.len == 3, "changed context appears as a new chip")
  p.clearContextDismissals()
  p.setContextChips(chips)
  check(p.contextChips.len == 3, "clearing dismissals restores dismissed chips")

# --- header identity is clickable and New Chat is a distinct action (#57) ----
block:
  let p = newAIPanel("Ask AI...")
  p.subtitle = "Built-in — DeepSeek / gpt-5.5"
  p.showModelControls = true
  var agentClicks = 0
  var modelClicks = 0
  var newChatClicks = 0
  p.onAgentMenu = proc(x, y: int) = inc agentClicks
  p.onModelMenu = proc(x, y: int) = inc modelClicks
  p.onNewChat = proc() = inc newChatClicks
  const Bounds = rect(0, 0, 320, 420)
  p.render(font, Bounds)
  let newChatRect = p.newChatBtnRect
  let agentBtnRect = p.agentBtnRect
  check(newChatRect.w > 0 and agentBtnRect.w > 0, "header buttons have hit rects")
  check(newChatRect.x + newChatRect.w <= agentBtnRect.x, "new chat and agent buttons do not overlap")
  check(p.headerAgentRect.w > 0 and p.headerModelRect.w > 0,
        "agent and model identity rects are clickable")
  proc click(x, y: int): bool =
    p.handleMouse(Event(kind: MouseDownEvent, x: x, y: y,
                        button: LeftButton, clicks: 1), Bounds)
  check(click(agentBtnRect.x + 5, agentBtnRect.y + 5), "agent button click consumed")
  check(agentClicks == 1, "agent menu button opens the agent menu")
  check(click(p.headerAgentRect.x + 2, p.headerAgentRect.y + 5), "identity agent click consumed")
  check(agentClicks == 2, "clicking agent identity opens the agent menu")
  check(click(p.headerModelRect.x + 2, p.headerModelRect.y + 5), "identity model click consumed")
  check(modelClicks == 1, "clicking model identity opens the model picker")
  check(click(newChatRect.x + 5, newChatRect.y + 5), "new chat click consumed")
  check(newChatClicks == 1, "new chat button starts a fresh chat")
  check(agentClicks == 2 and modelClicks == 1,
        "new chat does not open the agent menu")

# --- responsive composer toolbar (#60) --------------------------------------
block:
  let p = newAIPanel("Ask AI...")
  p.showModelControls = true
  p.showVariants = true
  p.activeModelName = "gpt-5.5"
  p.modelPreset = "lightweight"
  p.reasoningEffort = "high"
  p.planMode = true
  var modelClicks = 0
  var planClicks = 0
  var variantClicks = 0
  var moreClicks = 0
  p.onModelMenu = proc(x, y: int) = inc modelClicks
  p.onPlanModeToggle = proc() = inc planClicks
  p.onVariantsMenu = proc(x, y: int) = inc variantClicks
  p.onMoreMenu = proc(x, y: int) = inc moreClicks

  # Wide panel: full controls, model name + preset, labelled reasoning effort.
  drawn.setLen 0
  const Wide = rect(0, 0, 420, 420)
  let wideLayout = p.toolbarLayout(Wide)
  check(wideLayout.showModel and wideLayout.showPlan and wideLayout.showReasoning,
        "wide toolbar shows model, Plan/Build and reasoning controls")
  check(not wideLayout.showMore, "wide toolbar has no overflow button")
  p.render(font, Wide)
  var sawModelLabel = false
  var sawReasoningLabel = false
  var sawBoldPlan = false
  for rec in drawn:
    if rec.text == "gpt-5.5 · Light": sawModelLabel = true
    if rec.text == "Reasoning: High": sawReasoningLabel = true
    if rec.text == "Plan" and rec.f == Font(2): sawBoldPlan = true
  check(sawModelLabel, "toolbar shows model name and preset")
  check(sawReasoningLabel, "variants control is labelled as reasoning effort")
  check(sawBoldPlan, "active Plan segment uses bold emphasis")
  proc clickAt(r: Rect): bool =
    p.handleMouse(Event(kind: MouseDownEvent, x: r.x + r.w div 2,
                        y: r.y + r.h div 2, button: LeftButton, clicks: 1), Wide)
  check(clickAt(wideLayout.modelBtn) and modelClicks == 1, "model control click")
  check(clickAt(wideLayout.planBtn) and planClicks == 1, "Plan/Build click")
  check(clickAt(wideLayout.reasoningBtn) and variantClicks == 1, "reasoning control click")

  # Medium panel (default 280px): secondary controls fold into overflow so the
  # model selector keeps enough width to show the model name and preset.
  const Medium = rect(0, 0, 280, 420)
  let mediumLayout = p.toolbarLayout(Medium)
  check(mediumLayout.showModel and mediumLayout.showMore,
        "medium toolbar keeps the model selector and folds secondary controls")
  check(not mediumLayout.showPlan and not mediumLayout.showReasoning,
        "Plan/Build and reasoning are folded at medium width")
  for r in [mediumLayout.modelBtn, mediumLayout.moreBtn]:
    check(r.x >= 8 and r.x + r.w <= 280 - 8, "medium toolbar controls stay in bounds")
  drawn.setLen 0
  p.render(font, Medium)
  var mediumModelText = ""
  var mediumReasoningShown = false
  for rec in drawn:
    if rec.y == mediumLayout.modelBtn.y + (mediumLayout.modelBtn.h - 16) div 2 and
       rec.x == mediumLayout.modelBtn.x + 18:
      mediumModelText = rec.text
    if rec.text == "Reasoning: High": mediumReasoningShown = true
  check(mediumModelText == "gpt-5.5 · Light",
        "medium toolbar shows model name and preset in full")
  check(not mediumReasoningShown, "folded reasoning button is not drawn")
  let mediumMore = mediumLayout.moreBtn
  check(p.handleMouse(Event(kind: MouseDownEvent, x: mediumMore.x + 5,
    y: mediumMore.y + 5, button: LeftButton, clicks: 1), Medium) and moreClicks == 1,
    "overflow button opens secondary controls menu")

  # Narrow panel (200px): controls still fit with nothing overflowing.
  const Narrow = rect(0, 0, 200, 420)
  let narrowLayout = p.toolbarLayout(Narrow)
  check(narrowLayout.showModel and narrowLayout.showMore and not narrowLayout.showPlan,
        "narrow toolbar keeps model and overflow")
  for r in [narrowLayout.modelBtn, narrowLayout.moreBtn]:
    check(r.x >= 8 and r.x + r.w <= 200 - 8, "narrow toolbar controls stay in bounds")
  check(narrowLayout.modelBtn.x + narrowLayout.modelBtn.w <= narrowLayout.moreBtn.x,
        "narrow model and overflow buttons do not overlap")

# --- ACP model picker mode --------------------------------------------------
block:
  var dlg = newModelSelectDialog(font)
  var picked = ""
  var toggled = 0
  dlg.enabledModels = @["other/model"]  # built-in filter must not disable ACP rows
  dlg.onSelectAcpModel = proc(value: string) = picked = value
  dlg.onToggleModel = proc(p, m: string, e: bool) = inc toggled
  let opts = @[
    (value: "kimi-code/k3.2-flash", label: "K3.2 Flash"),
    (value: "kimi-code/k3.1-pro", label: "K3.1 Pro")
  ]
  dlg.showAcpModels(opts, "kimi-code/k3.1-pro")
  check(dlg.isVisible and dlg.acpMode, "ACP model dialog opens in ACP mode")
  check(dlg.selectedIndex == 1 and dlg.items.len == 2,
        "ACP dialog preselects current model without Auto row")

  discard dlg.handleInput(Event(kind: KeyDownEvent, key: KeySpace))
  check(toggled == 0, "Space does not toggle enablement in ACP mode")
  discard dlg.handleInput(Event(kind: KeyDownEvent, key: KeyEnter))
  check(picked == "kimi-code/k3.1-pro" and not dlg.isVisible,
        "Enter picks highlighted ACP model and closes dialog")

  dlg.showAcpModels(opts, "kimi-code/k3.2-flash")
  discard dlg.handleInput(Event(kind: MouseDownEvent, x: dlg.bounds.x + 20,
                                y: dlg.bounds.y + 44 + 28 + 14,
                                button: LeftButton, clicks: 1))
  check(picked == "kimi-code/k3.1-pro" and not dlg.isVisible,
        "click picks ACP model row")

  dlg.setModels(@[("deepseek", "deepseek-v4-flash", "DeepSeek")])
  check(not dlg.acpMode, "setModels switches dialog back out of ACP mode")

block:
  let p = newAIPanel("Ask AI...")
  p.showModelControls = true
  p.acpModelMode = true
  p.activeModelName = "K3.2 Flash"
  p.modelPreset = "lightweight"
  const Bounds = rect(0, 0, 420, 420)
  drawn.setLen 0
  p.render(font, Bounds)
  var sawPlainModel = false
  var sawPresetSuffix = false
  for rec in drawn:
    if rec.text == "K3.2 Flash": sawPlainModel = true
    if rec.text.contains("· Light"): sawPresetSuffix = true
  check(sawPlainModel and not sawPresetSuffix,
        "ACP toolbar shows model name without Light/Heavy preset suffix")

block:
  var dlg = newModelSelectDialog(font)
  dlg.showPermission("Permission: Run tests", "命令: nimble test\nPath: src/a.nim", 42, @[
    (value: "allow_once", label: "Allow once"),
    (value: "reject_once", label: "Reject")
  ])
  check(dlg.isVisible and dlg.permissionMode and dlg.contextTag == 42,
        "permission dialog opens in permission mode")
  check(dlg.detailText.contains("nimble test"), "permission detail text stored")
  dlg.centerOnScreen(1200, 800)
  dlg.render(1200, 800)
  var sawDetail = false
  for rec in drawn:
    if rec.text.contains("nimble test"): sawDetail = true
  check(sawDetail, "permission detail rendered on dialog")

  var chosen = ""
  var dismissedTag = -1
  dlg.onSelectAcpModel = proc(optionId: string) = chosen = optionId
  dlg.onDismissed = proc(tag: int) = dismissedTag = tag
  discard dlg.handleInput(Event(kind: KeyDownEvent, key: KeyEsc, mods: {}))
  check(not dlg.isVisible and dismissedTag == 42 and chosen.len == 0,
        "Esc on permission dialog reports cancelled with matching tag")

  dlg.showPermission("Permission: Run tests", "$ nimble test", 43, @[
    (value: "allow_once", label: "Allow once"),
    (value: "reject_once", label: "Reject")
  ])
  dlg.onSelectAcpModel = proc(optionId: string) = chosen = optionId
  dlg.onDismissed = proc(tag: int) = dismissedTag = tag
  discard dlg.handleInput(Event(kind: KeyDownEvent, key: KeyEnter, mods: {}))
  check(not dlg.isVisible and chosen == "allow_once" and dismissedTag == 42,
        "Enter on permission option chooses option without firing dismiss callback")

  dlg.showAcpModels(@[(value: "m1", label: "Model 1")], "m1")
  check(not dlg.permissionMode and dlg.detailText.len == 0 and dlg.bounds.h == 460,
        "showAcpModels resets permission mode and restores dialog height")

# --- thinking codicon header and monospace code font (#72) --------------------
block:
  let panel = newAIPanel("Ask AI...")
  panel.codeFont = Font(77)
  let content = "Intro\n\n```nim\nlet alpha = 1\nlet beta = 22\n```\n\nUse `foo(x)` here."
  panel.messages = @[ChatMessage(role: "assistant",
    content: content, thinking: "Reasoning body",
    segments: markdownToSegments(content))]
  const Bounds = rect(0, 0, 360, 500)
  drawn.setLen 0
  fills.setLen 0
  panel.render(font, Bounds)

  var thinkingLabel, thinkingBody: TextRec
  var foundLabel = false
  var foundBody = false
  var codeLines: seq[TextRec] = @[]
  var inlineCode, plainInlineText: TextRec
  var foundInlineCode = false
  var foundPlainText = false
  var hasEmoji = false

  for rec in drawn:
    if "💭" in rec.text: hasEmoji = true
    if rec.text == "Thinking":
      thinkingLabel = rec
      foundLabel = true
    if rec.text == "Reasoning body":
      thinkingBody = rec
      foundBody = true
    if rec.text == "let alpha = 1" or rec.text == "let beta = 22":
      codeLines.add(rec)
    if rec.text == "foo(x)":
      inlineCode = rec
      foundInlineCode = true
  for rec in drawn:
    if inlineCode.f != Font(0) and rec.y == inlineCode.y and "Use" in rec.text:
      plainInlineText = rec
      foundPlainText = true

  check(not hasEmoji, "thinking header no longer draws the 💭 emoji")
  check(foundLabel, "thinking header label text is drawn")
  check(foundBody and thinkingBody.x == thinkingLabel.x,
        "thinking body aligns with thinking label")
  check(thinkingLabel.f == font, "thinking label uses UI font")

  check(codeLines.len == 2, "both code block lines drawn unwrapped")
  for rec in codeLines:
    check(rec.f == Font(77), "code block line drawn with codeFont")
  check(codeLines[1].y - codeLines[0].y == 20,
        "code block line advance uses codeFont line height")
  var foundCodeBg20 = false
  for frec in fills:
    if frec.r.y == codeLines[0].y and frec.r.h == 20 and frec.r.w > 0:
      foundCodeBg20 = true
  check(foundCodeBg20, "code block background height matches codeFont line height")

  check(foundInlineCode and inlineCode.f == Font(77),
        "inline code drawn with codeFont")
  check(foundPlainText and plainInlineText.f == font,
        "surrounding prose on same line still uses UI font")

  # Fallback: without codeFont set, code renders with the passed UI font.
  let p2 = newAIPanel("Ask AI...")
  p2.messages = @[ChatMessage(role: "assistant", content: "```\nx = 1\n```",
    segments: markdownToSegments("```\nx = 1\n```"))]
  drawn.setLen 0
  p2.render(font, Bounds)
  var sawFallbackCode = false
  for rec in drawn:
    if rec.text == "x = 1" and rec.f == font: sawFallbackCode = true
  check(sawFallbackCode, "code font falls back to UI font when unset")

echo "All AI UI tests passed!"
