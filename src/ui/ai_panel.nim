## AI Chat Panel
## Right-side panel for AI conversations

import std/strutils
import uirelays
import uirelays/screen
import uirelays/input
import theme, icons
import ../utils/md_segments
import ../utils/ime_cocoa

const
  HeaderHeight = 32
  InputHeight* = 96        ## Base composer area height (fits two lines).
  MaxInputHeight* = 240    ## Composer grows up to this height, then scrolls.
  ToolbarHeight = 24
  InputPaddingX = 8
  InputPaddingY = 8
  InputChrome = ToolbarHeight + 12 + InputPaddingY * 2
  MinInnerHeight = InputHeight - InputChrome
  SendButtonSize = 24
  SendButtonInset = 4
  InputRightGutter = 32    ## Keeps wrapped text clear of the send button.
  InputScrollStep = 3      ## Visual lines moved per wheel notch.
  MessagePadding = 8
  MessageGap = 4
  ThinkingIconSize = 16
  ThinkingIconGap = 6
  ThinkingTextIndent = ThinkingIconSize + ThinkingIconGap
  HeaderButtonSize = 26
  HeaderButtonGap = 4
  HeaderButtonRightPad = 8
  ContextChipHeight = 22
  ContextChipRowHeight = 26
  ContextChipGap = 4
  ContextChipPadX = 6
  ContextChipCloseSize = 14
  ContextChipMinWidth = 48
  ModelButtonMinWidth = 92
  PlanBuildWidth = 72
  ReasoningButtonWidth = 132
  OverflowButtonWidth = 28
  ToolbarGap = 6
  MaxMessages = 200        ## Cap stored messages to bound memory growth.
  MaxInputLen = 8000       ## Cap input text to prevent pathological input.
  InputUndoLimit = 100     ## Cap composer undo history.
  InputUndoCoalesceMs = 700
  StreamingAnimFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

proc runeLenAt(s: string, pos: int): int =
  ## Byte length of the UTF-8 rune starting at pos.
  if pos < 0 or pos >= s.len:
    return 0
  let b = ord(s[pos])
  if b < 0x80: 1
  elif (b and 0xE0) == 0xC0: 2
  elif (b and 0xF0) == 0xE0: 3
  elif (b and 0xF8) == 0xF0: 4
  else: 1

proc prevRuneBoundary(s: string, bytePos: int): int =
  ## Return the byte index of the rune boundary immediately before bytePos.
  if bytePos <= 0:
    return 0
  if bytePos >= s.len:
    var i = s.len - 1
    while i > 0 and (ord(s[i]) and 0xC0) == 0x80: dec i
    return i
  var i = bytePos - 1
  while i > 0 and (ord(s[i]) and 0xC0) == 0x80: dec i
  i

proc nextRuneBoundary(s: string, bytePos: int): int =
  ## Return the byte index immediately after the rune at bytePos.
  if bytePos >= s.len:
    return s.len
  if bytePos < 0:
    return 0
  min(s.len, bytePos + max(1, runeLenAt(s, bytePos)))

type
  ContextChip* = object
    ## One removable context item shown above the composer and injected into
    ## the prompt when the user sends a message.
    kind*: string      ## "file", "cursor" or "selection"
    label*: string     ## Short text shown on the chip
    payload*: string   ## Prompt fragment injected when the chip is active
    key*: string       ## Stable identity used to remember dismissals

  ToolbarLayout* = object
    modelBtn*: Rect
    planBtn*: Rect
    reasoningBtn*: Rect
    moreBtn*: Rect
    showModel*: bool
    showPlan*: bool
    showReasoning*: bool
    showMore*: bool

  ChatMessage* = object
    role*: string
    content*: string
    thinking*: string   ## Reasoning/thinking content, shown separately (muted)
    segments*: seq[MdSegment]  ## Cached parsed markdown segments for assistant messages.

  MdChunk* = object
    kind*: MdSegmentKind
    text*: string
    url*: string

  MdLine* = object
    chunks*: seq[MdChunk]
    level*: int
    prefix*: string
    indent*: int
    codeBg*: bool
    leftBar*: bool
    isRule*: bool
    lineHeight*: int

  BubbleLayout = object
    x, y, w, h: int
    textColor: Color
    bgColor: Color
    accentBar: bool
    lines: seq[MdLine]
    hasThinking: bool
    thinkingLines: seq[string]
    messageIndex: int

  VisualLine* = object
    ## One rendered visual line of the composer and the byte range of the
    ## source text it displays. Bytes in the gap between lines (wrapping space
    ## or newline) are not rendered.
    text*: string
    startByte*: int
    endByte*: int

  TextLayout* = object
    lines*: seq[VisualLine]

  InputSnapshot = object
    text: string
    cursorPos: int
    selectionStart: int
    selectionEnd: int

  AIPanel* = ref object
    messages*: seq[ChatMessage]
    inputText*: string
    compositionText*: string   ## Active IME marked-text preview at the caret.
    cursorPos*: int
    selectionStart*: int
    selectionEnd*: int
    scrollOffset*: int
    focused*: bool
    isStreaming*: bool
    cursorVisible*: bool
    lastBlinkTick*: int
    onSend*: proc(text: string)
    onNewSession*: proc()
    onNewChat*: proc()
    onStop*: proc()
    onAgentMenu*: proc(x, y: int)
    onModelMenu*: proc(x, y: int)
    onPlanModeToggle*: proc()
    onVariantsMenu*: proc(x, y: int)
    onMoreMenu*: proc(x, y: int)
    hoverAgentMenu*: bool
    hoverNewChat*: bool
    hoverAgentIdentity*: bool
    hoverModelIdentity*: bool
    hoverMoreMenu*: bool
    hoverSendButton*: bool
    hoverModelMenu*: bool
    hoverPlanMode*: bool
    hoverVariants*: bool
    hoverInput*: bool
    hoverContextChipClose*: int
    placeholder*: string
    subtitle*: string
    activeModelName*: string     ## Short model name shown in the composer toolbar.
    modelPreset*: string
    acpModelMode*: bool            ## External ACP agent model picker (no Light/Heavy preset suffix).
    showModelControls*: bool
    showVariants*: bool          ## Show the reasoning-effort variants button (thinking-capable provider only).
    reasoningEffort*: string     ## Current effort label shown on the variants button ("high"/"max").
    planMode*: bool
    userScrolledUp*: bool
    rightClickedMessageIndex*: int
    codeFont*: Font                  ## Monospace font for code blocks/inline code; falls back to UI font if 0.
    contextChips*: seq[ContextChip]
    dismissedContext: seq[string]
    # Geometry cached by render for hit-testing header identity and chips.
    newChatBtnRect*: Rect
    agentBtnRect*: Rect
    headerAgentRect*: Rect
    headerModelRect*: Rect
    contextChipRects*: seq[Rect]
    # Composer layout / editing state
    composerHeight*: int         ## Current composer area height (grows with content).
    inputScrollTop*: int         ## First visible visual line when the composer scrolls.
    inputLayout*: TextLayout
    layoutFont: Font
    layoutWidth: int
    layoutText: string
    layoutValid: bool
    lastLineHeight: int
    mouseSelecting: bool
    mouseSelAnchor: int
    desiredCaretX: int
    hasDesiredCaretX: bool
    undoStack: seq[InputSnapshot]
    redoStack: seq[InputSnapshot]
    lastEditCoalesce: bool
    lastEditTick: int
    # Cached bubble layouts to avoid recomputing every frame
    cachedBubbles: seq[BubbleLayout]
    cachedBoundsW: int
    cachedContentHeight: int
    cachedLineHeight: int
    cachedCodeFont: Font
    cachedBgColor: Color
    cachedBubblesValid: bool

proc invalidateBubbleCache*(panel: AIPanel) {.inline.} =
  panel.cachedBubblesValid = false

proc newAIPanel*(placeholder: string = "Ask AI..."): AIPanel =
  AIPanel(
    messages: @[],
    inputText: "",
    cursorPos: 0,
    selectionStart: 0,
    selectionEnd: 0,
    scrollOffset: 0,
    focused: false,
    isStreaming: false,
    cursorVisible: true,
    lastBlinkTick: 0,
    onSend: nil,
    onNewSession: nil,
    onNewChat: nil,
    onStop: nil,
    onAgentMenu: nil,
    onModelMenu: nil,
    onPlanModeToggle: nil,
    onVariantsMenu: nil,
    onMoreMenu: nil,
    hoverAgentMenu: false,
    hoverNewChat: false,
    hoverAgentIdentity: false,
    hoverModelIdentity: false,
    hoverMoreMenu: false,
    hoverSendButton: false,
    hoverModelMenu: false,
    hoverPlanMode: false,
    hoverVariants: false,
    hoverInput: false,
    hoverContextChipClose: -1,
    placeholder: placeholder,
    subtitle: "",
    activeModelName: "",
    modelPreset: "lightweight",
    acpModelMode: false,
    showModelControls: false,
    showVariants: false,
    reasoningEffort: "high",
    planMode: false,
    userScrolledUp: false,
    rightClickedMessageIndex: -1,
    contextChips: @[],
    dismissedContext: @[],
    newChatBtnRect: rect(0, 0, 0, 0),
    agentBtnRect: rect(0, 0, 0, 0),
    headerAgentRect: rect(0, 0, 0, 0),
    headerModelRect: rect(0, 0, 0, 0),
    contextChipRects: @[],
    composerHeight: InputHeight,
    inputScrollTop: 0,
    inputLayout: TextLayout(lines: @[]),
    layoutFont: Font(0),
    layoutWidth: 0,
    layoutText: "",
    layoutValid: false,
    lastLineHeight: 16,
    mouseSelecting: false,
    mouseSelAnchor: 0,
    desiredCaretX: 0,
    hasDesiredCaretX: false,
    undoStack: @[],
    redoStack: @[],
    lastEditCoalesce: false,
    lastEditTick: 0,
    cachedBubbles: @[],
    cachedBoundsW: 0,
    cachedContentHeight: 0,
    cachedLineHeight: 0,
    cachedBgColor: color(0, 0, 0, 0),
    cachedBubblesValid: false
  )

# ---------------------------------------------------------------------------
# Composer text layout
# ---------------------------------------------------------------------------

proc layoutParagraph(text: string; paraStart, paraEnd: int; font: Font; maxW: int;
                     lines: var seq[VisualLine]) =
  ## Wrap one paragraph (no newline inside) into visual lines that carry byte
  ## offsets into the source text. Wrapping spaces and newlines are left as
  ## gaps between consecutive lines.
  if paraStart >= paraEnd:
    lines.add(VisualLine(text: "", startByte: paraStart, endByte: paraStart))
    return
  if maxW <= 0:
    lines.add(VisualLine(text: text[paraStart ..< paraEnd],
                         startByte: paraStart, endByte: paraEnd))
    return

  var lineStart = paraStart
  var lineEnd = paraStart
  var lineW = 0
  var pos = paraStart
  while pos < paraEnd:
    if text[pos] == ' ':
      let spaceStart = pos
      while pos < paraEnd and text[pos] == ' ':
        inc pos
      lineW += font.measureText(text[spaceStart ..< pos]).w
      lineEnd = pos
      continue
    let wordStart = pos
    while pos < paraEnd and text[pos] != ' ':
      inc pos
    let wordEnd = pos
    let wordW = font.measureText(text[wordStart ..< wordEnd]).w

    if lineEnd > lineStart and lineW + wordW > maxW:
      var trimEnd = lineEnd
      while trimEnd > lineStart and text[trimEnd - 1] == ' ':
        dec trimEnd
      if trimEnd > lineStart:
        lines.add(VisualLine(text: text[lineStart ..< trimEnd],
                             startByte: lineStart, endByte: trimEnd))
        lineStart = wordStart
        lineEnd = wordStart
        lineW = 0
        pos = wordStart
        continue
      lineStart = wordStart
      lineEnd = wordStart
      lineW = 0

    if wordW > maxW:
      # Overlong token (long URL or unspaced CJK run): measure each rune once,
      # then greedily pack runes by accumulated width in O(n) total work.
      var runeStarts: seq[int] = @[]
      var runeWidths: seq[int] = @[]
      var r = wordStart
      while r < wordEnd:
        let nb = nextRuneBoundary(text, r)
        runeStarts.add(r)
        runeWidths.add(font.measureText(text[r ..< nb]).w)
        r = nb
      var chunkStart = wordStart
      var chunkW = 0
      for i in 0 ..< runeStarts.len:
        let curStart = runeStarts[i]
        if curStart > chunkStart and chunkW + runeWidths[i] > maxW:
          lines.add(VisualLine(text: text[chunkStart ..< curStart],
                               startByte: chunkStart, endByte: curStart))
          chunkStart = curStart
          chunkW = 0
        chunkW += runeWidths[i]
      lineStart = chunkStart
      lineEnd = wordEnd
      lineW = chunkW
    else:
      lineEnd = wordEnd
      lineW += wordW

  if lineEnd > lineStart:
    lines.add(VisualLine(text: text[lineStart ..< lineEnd],
                         startByte: lineStart, endByte: lineEnd))
  else:
    lines.add(VisualLine(text: "", startByte: lineStart, endByte: lineStart))

proc layoutText*(text: string, font: Font, maxW: int): TextLayout =
  ## Lay out composer text into visual lines with byte ranges. This is the
  ## single source of truth for rendering, caret placement, selection spans and
  ## mouse hit-testing.
  if text.len == 0:
    result.lines = @[VisualLine(text: "", startByte: 0, endByte: 0)]
    return
  var paraStart = 0
  for i in 0 .. text.len:
    if i == text.len or text[i] == '\n':
      layoutParagraph(text, paraStart, i, font, maxW, result.lines)
      paraStart = i + 1

proc caretLocation(layout: TextLayout, bytePos: int): tuple[line, rel: int] =
  ## Map a byte offset to its visual line and byte offset within that line's
  ## rendered text. Offsets inside a wrap gap snap to the previous line's end;
  ## a boundary shared by two lines (hard-broken word) belongs to the next line.
  if layout.lines.len == 0:
    return (0, 0)
  for i, line in layout.lines:
    if bytePos < line.startByte:
      if i > 0:
        return (i - 1, layout.lines[i - 1].text.len)
      return (i, 0)
    if bytePos < line.endByte:
      return (i, bytePos - line.startByte)
    if bytePos == line.endByte:
      if i + 1 < layout.lines.len and
         layout.lines[i + 1].startByte == line.endByte:
        return (i + 1, 0)
      return (i, line.text.len)
  let last = layout.lines.len - 1
  (last, layout.lines[last].text.len)

proc normalizeCaretRight(layout: TextLayout, pos: int): int =
  ## Snap a position in a wrap gap forward to the next visual line start.
  for line in layout.lines:
    if pos <= line.endByte:
      if pos < line.startByte:
        return line.startByte
      return pos
  pos

proc normalizeCaretLeft(layout: TextLayout, pos: int): int =
  ## Snap a position in a wrap gap back to the previous visual line end.
  if layout.lines.len == 0:
    return pos
  for i, line in layout.lines:
    if pos <= line.endByte:
      if pos < line.startByte:
        if i > 0:
          return layout.lines[i - 1].endByte
        return line.startByte
      return pos
  pos

proc caretVisualPos*(layout: TextLayout, bytePos: int, font: Font): tuple[line, x: int] =
  ## Visual line index and pixel x offset of a text byte position.
  if layout.lines.len == 0:
    return (0, 0)
  let loc = caretLocation(layout, bytePos)
  let lineText = layout.lines[loc.line].text
  let rel = clamp(loc.rel, 0, lineText.len)
  (loc.line, font.measureText(lineText[0 ..< rel]).w)

proc byteOffsetAtX(lineText: string, font: Font, x: int): int =
  ## Byte offset within a visual line whose caret position is closest to x.
  if x <= 0 or lineText.len == 0:
    return 0
  var bestPos = 0
  var bestDist = abs(x)
  var off = 0
  while off < lineText.len:
    let nb = nextRuneBoundary(lineText, off)
    let w = font.measureText(lineText[0 ..< nb]).w
    let d = abs(w - x)
    if d < bestDist:
      bestDist = d
      bestPos = nb
    off = nb
  bestPos

proc posFromPoint*(layout: TextLayout, font: Font, x, y, lineHeight, scrollTop: int): int =
  ## Byte position in the source text for a point relative to the text origin.
  if layout.lines.len == 0:
    return 0
  let lh = max(1, lineHeight)
  let lineIdx = clamp(scrollTop + (if y < 0: 0 else: y div lh),
                      0, layout.lines.len - 1)
  let line = layout.lines[lineIdx]
  line.startByte + byteOffsetAtX(line.text, font, x)

proc selectionSpans*(layout: TextLayout, selStart, selEnd: int, font: Font):
    seq[tuple[line, x, w: int]] =
  ## Per-visual-line highlight spans for the selected byte range.
  if selStart >= selEnd:
    return
  for i, line in layout.lines:
    if selStart <= line.endByte and selEnd > line.startByte:
      let s = max(selStart, line.startByte)
      let e = min(selEnd, line.endByte)
      let relS = clamp(s - line.startByte, 0, line.text.len)
      let relE = clamp(e - line.startByte, 0, line.text.len)
      let x0 = font.measureText(line.text[0 ..< relS]).w
      let x1 = font.measureText(line.text[0 ..< relE]).w
      if x1 > x0 or (selStart <= line.startByte and selEnd > line.endByte):
        result.add((i, x0, max(0, x1 - x0)))

proc isWordByte(c: char): bool {.inline.} =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_'} or ord(c) >= 0x80

proc wordBoundsAt*(text: string, pos: int): tuple[startByte, endByte: int] =
  ## Word (or whitespace/punctuation run) around pos for double-click selection.
  if text.len == 0:
    return (0, 0)
  var p = clamp(pos, 0, text.len)
  if p >= text.len:
    p = prevRuneBoundary(text, text.len)
  if p > 0 and p < text.len and text[p] == ' ':
    # A caret at the trailing edge of a word still selects that word.
    let prev = prevRuneBoundary(text, p)
    if prev < p and isWordByte(text[prev]):
      p = prev
  if p >= text.len:
    return (text.len, text.len)
  let c = text[p]
  proc sameClass(a, b: char): bool =
    if a == ' ' and b == ' ': true
    elif a == '\n' and b == '\n': true
    elif a in {' ', '\n'} or b in {' ', '\n'}: false
    else: isWordByte(a) == isWordByte(b)
  var start = p
  while start > 0:
    let prev = prevRuneBoundary(text, start)
    if prev >= start or not sameClass(c, text[prev]):
      break
    start = prev
  var stop = p
  while stop < text.len:
    let nb = nextRuneBoundary(text, stop)
    if nb <= stop or not sameClass(c, text[stop]):
      break
    stop = nb
  (start, stop)

proc paragraphBoundsAt(text: string, pos: int): tuple[startByte, endByte: int] =
  let p = clamp(pos, 0, text.len)
  var s = p
  while s > 0 and text[s - 1] != '\n': dec s
  var e = p
  while e < text.len and text[e] != '\n': inc e
  (s, e)

# ---------------------------------------------------------------------------
# Composer geometry
# ---------------------------------------------------------------------------

proc contextRowHeight(panel: AIPanel): int =
  ## Extra band above the toolbar for context chips when the model toolbar is
  ## present. Without the toolbar, chips reuse the existing top inset band.
  if panel.showModelControls and panel.contextChips.len > 0:
    ContextChipRowHeight
  else:
    0

proc contextChipsTop(panel: AIPanel, area: Rect): int =
  area.y + 4

proc toolbarTop(panel: AIPanel, area: Rect): int =
  area.y + panel.contextRowHeight + 4

proc inputAreaBounds*(panel: AIPanel, bounds: Rect): Rect =
  rect(bounds.x, bounds.y + bounds.h - panel.composerHeight,
       bounds.w, panel.composerHeight)

proc inputFieldBounds*(panel: AIPanel, bounds: Rect): Rect =
  let area = panel.inputAreaBounds(bounds)
  rect(area.x + MessagePadding, area.y + panel.contextRowHeight + ToolbarHeight + 6,
       max(0, bounds.w - MessagePadding * 2),
       max(0, area.h - panel.contextRowHeight - ToolbarHeight - 12))

proc messagesAreaBounds*(panel: AIPanel, bounds: Rect): Rect =
  rect(bounds.x, bounds.y + HeaderHeight, bounds.w,
       max(0, bounds.h - HeaderHeight - panel.composerHeight))

proc contextChipCloseRect*(chipRect: Rect): Rect =
  rect(chipRect.x + chipRect.w - ContextChipPadX - ContextChipCloseSize,
       chipRect.y + (chipRect.h - ContextChipCloseSize) div 2,
       ContextChipCloseSize, ContextChipCloseSize)

proc toolbarLayout*(panel: AIPanel, bounds: Rect): ToolbarLayout =
  ## Responsive toolbar geometry shared by rendering and hit-testing.
  ## Wide panels show every control; narrow panels fold secondary controls
  ## (reasoning effort first, then Plan/Build) into an overflow menu.
  result = ToolbarLayout()
  if not panel.showModelControls:
    return
  let area = panel.inputAreaBounds(bounds)
  let top = panel.toolbarTop(area)
  let h = ToolbarHeight - 2
  let innerW = max(0, bounds.w - MessagePadding * 2)
  let x0 = bounds.x + MessagePadding
  if innerW <= 0:
    return
  result.showModel = true
  let fullW = ModelButtonMinWidth + ToolbarGap + PlanBuildWidth +
              ToolbarGap + ReasoningButtonWidth
  if panel.showVariants and innerW >= fullW:
    let modelW = max(ModelButtonMinWidth,
                     innerW - PlanBuildWidth - ReasoningButtonWidth - ToolbarGap * 2)
    result.modelBtn = rect(x0, top, modelW, h)
    result.planBtn = rect(result.modelBtn.x + modelW + ToolbarGap, top, PlanBuildWidth, h)
    result.reasoningBtn = rect(result.planBtn.x + PlanBuildWidth + ToolbarGap, top,
                               ReasoningButtonWidth, h)
    result.showPlan = true
    result.showReasoning = true
  elif not panel.showVariants and innerW >= ModelButtonMinWidth + ToolbarGap + PlanBuildWidth:
    let modelW = max(ModelButtonMinWidth, innerW - PlanBuildWidth - ToolbarGap)
    result.modelBtn = rect(x0, top, modelW, h)
    result.planBtn = rect(result.modelBtn.x + modelW + ToolbarGap, top, PlanBuildWidth, h)
    result.showPlan = true
  else:
    # Narrow panel: give the model selector priority so the model name and
    # preset stay readable, and fold secondary controls into overflow.
    let modelW = max(0, innerW - OverflowButtonWidth - ToolbarGap)
    result.modelBtn = rect(x0, top, modelW, h)
    result.moreBtn = rect(result.modelBtn.x + modelW + ToolbarGap, top,
                          OverflowButtonWidth, h)
    result.showMore = true

proc headerButtonRects(bounds: Rect): tuple[newChat, agent: Rect] =
  let y = bounds.y + (HeaderHeight - HeaderButtonSize) div 2
  let agent = rect(bounds.x + bounds.w - HeaderButtonRightPad - HeaderButtonSize,
                   y, HeaderButtonSize, HeaderButtonSize)
  let newChat = rect(agent.x - HeaderButtonGap - HeaderButtonSize,
                     y, HeaderButtonSize, HeaderButtonSize)
  (newChat, agent)

proc contextChipRectsForRender(panel: AIPanel, bounds: Rect, font: Font): seq[Rect] =
  result = @[]
  let count = panel.contextChips.len
  if count == 0:
    return
  let area = panel.inputAreaBounds(bounds)
  let top = panel.contextChipsTop(area)
  var x = bounds.x + MessagePadding
  let maxX = bounds.x + bounds.w - MessagePadding
  for i, chip in panel.contextChips:
    let remainingCount = count - i
    let avail = maxX - x
    let share = (avail - ContextChipGap * (remainingCount - 1)) div remainingCount
    if share < ContextChipMinWidth:
      break
    let labelW = font.measureText(chip.label).w
    let wantedW = ContextChipPadX + labelW + 4 + ContextChipCloseSize + ContextChipPadX
    let w = min(wantedW, share)
    result.add(rect(x, top, w, ContextChipHeight))
    x += w + ContextChipGap

proc contextChipCloseAt(panel: AIPanel, x, y: int): int =
  for i, r in panel.contextChipRects:
    if contextChipCloseRect(r).contains(point(x, y)):
      return i
  -1

proc contextChipBodyAt(panel: AIPanel, x, y: int): int =
  for i, r in panel.contextChipRects:
    if r.contains(point(x, y)):
      return i
  -1


proc sendButtonBounds(field: Rect): Rect =
  rect(field.x + field.w - SendButtonSize - SendButtonInset,
       field.y + field.h - SendButtonSize - SendButtonInset,
       SendButtonSize, SendButtonSize)


proc visibleInputLines(panel: AIPanel): int =
  let lineH = max(1, panel.lastLineHeight)
  let innerH = max(0, panel.composerHeight - InputChrome)
  max(1, innerH div lineH)

proc ensureCaretVisible(panel: AIPanel) =
  let visible = panel.visibleInputLines()
  let (line, _) = caretLocation(panel.inputLayout, panel.cursorPos)
  if line < panel.inputScrollTop:
    panel.inputScrollTop = line
  elif line >= panel.inputScrollTop + visible:
    panel.inputScrollTop = line - visible + 1
  let maxTop = max(0, panel.inputLayout.lines.len - visible)
  panel.inputScrollTop = clamp(panel.inputScrollTop, 0, maxTop)

proc refreshInputLayout(panel: AIPanel, font: Font, maxW: int) =
  let lineH = max(1, font.getFontMetrics().lineHeight)
  var rebuilt = false
  if not panel.layoutValid or panel.layoutFont != font or
     panel.layoutWidth != maxW or panel.layoutText != panel.inputText:
    panel.inputLayout = layoutText(panel.inputText, font, maxW)
    panel.layoutFont = font
    panel.layoutWidth = maxW
    panel.layoutText = panel.inputText
    panel.layoutValid = true
    panel.hasDesiredCaretX = false
    rebuilt = true
  panel.lastLineHeight = lineH
  let lineCount = max(1, panel.inputLayout.lines.len)
  let needed = InputChrome + panel.contextRowHeight + max(MinInnerHeight, lineCount * lineH)
  panel.composerHeight = clamp(needed, InputHeight, MaxInputHeight)
  let visible = panel.visibleInputLines()
  let maxTop = max(0, lineCount - visible)
  panel.inputScrollTop = clamp(panel.inputScrollTop, 0, maxTop)
  if rebuilt:
    panel.ensureCaretVisible()

proc ensureInputLayout(panel: AIPanel) =
  panel.refreshInputLayout(panel.layoutFont, panel.layoutWidth)

proc resetInputBlink(panel: AIPanel) =
  panel.cursorVisible = true
  panel.lastBlinkTick = getTicks()

proc inputEdited(panel: AIPanel) =
  ## Re-layout after an edit and keep the caret in view.
  panel.ensureInputLayout()
  panel.ensureCaretVisible()
  panel.hasDesiredCaretX = false

proc handleComposition*(panel: AIPanel, text: string) =
  ## Update the IME marked-text preview shown at the caret (not yet committed).
  panel.compositionText = text
  panel.resetInputBlink()
  if panel.layoutWidth > 0:
    panel.ensureInputLayout()
    panel.ensureCaretVisible()

# ---------------------------------------------------------------------------
# Composer undo / redo
# ---------------------------------------------------------------------------

proc inputSnapshot(panel: AIPanel): InputSnapshot =
  InputSnapshot(text: panel.inputText, cursorPos: panel.cursorPos,
                selectionStart: panel.selectionStart,
                selectionEnd: panel.selectionEnd)

proc applyInputSnapshot(panel: AIPanel, snap: InputSnapshot) =
  panel.inputText = snap.text
  panel.cursorPos = clamp(snap.cursorPos, 0, snap.text.len)
  panel.selectionStart = clamp(snap.selectionStart, 0, snap.text.len)
  panel.selectionEnd = clamp(snap.selectionEnd, 0, snap.text.len)
  panel.resetInputBlink()
  panel.inputEdited()

proc pushUndo(panel: AIPanel, coalesce: bool) =
  let now = getTicks()
  if coalesce and panel.lastEditCoalesce and panel.undoStack.len > 0 and
     now - panel.lastEditTick < InputUndoCoalesceMs:
    panel.lastEditTick = now
    panel.redoStack.setLen(0)
    return
  panel.undoStack.add(panel.inputSnapshot())
  if panel.undoStack.len > InputUndoLimit:
    panel.undoStack.delete(0)
  panel.redoStack.setLen(0)
  panel.lastEditCoalesce = coalesce
  panel.lastEditTick = now

proc undoInput(panel: AIPanel): bool =
  if panel.undoStack.len == 0:
    return false
  let cur = panel.inputSnapshot()
  let snap = panel.undoStack.pop()
  panel.redoStack.add(cur)
  panel.applyInputSnapshot(snap)
  panel.lastEditCoalesce = false
  true

proc redoInput(panel: AIPanel): bool =
  if panel.redoStack.len == 0:
    return false
  let cur = panel.inputSnapshot()
  let snap = panel.redoStack.pop()
  panel.undoStack.add(cur)
  panel.applyInputSnapshot(snap)
  panel.lastEditCoalesce = false
  true

proc setContextChips*(panel: AIPanel, chips: seq[ContextChip]) =
  ## Sync the current editor context into removable composer chips. Chips the
  ## user dismissed stay hidden until the underlying context changes or the
  ## user sends a message.
  var effective: seq[ContextChip] = @[]
  for chip in chips:
    var key = chip.key
    if key.len == 0:
      key = chip.kind & "|" & chip.payload
    if key notin panel.dismissedContext:
      var c = chip
      c.key = key
      effective.add(c)
  var changed = effective.len != panel.contextChips.len
  if not changed:
    for i in 0 ..< effective.len:
      if effective[i].key != panel.contextChips[i].key or
         effective[i].label != panel.contextChips[i].label or
         effective[i].payload != panel.contextChips[i].payload:
        changed = true
        break
  if changed:
    panel.contextChips = effective
    panel.contextChipRects = @[]
    panel.layoutValid = false
    if panel.layoutWidth > 0:
      panel.ensureInputLayout()

proc dismissContextChip*(panel: AIPanel, index: int) =
  if index < 0 or index >= panel.contextChips.len:
    return
  let key = panel.contextChips[index].key
  if key.len > 0 and key notin panel.dismissedContext:
    panel.dismissedContext.add(key)
  panel.contextChips.delete(index)
  panel.contextChipRects = @[]
  panel.layoutValid = false
  if panel.layoutWidth > 0:
    panel.ensureInputLayout()

proc clearContextDismissals*(panel: AIPanel) =
  panel.dismissedContext.setLen(0)

proc resetInputEditingState(panel: AIPanel) =
  panel.undoStack.setLen(0)
  panel.redoStack.setLen(0)
  panel.lastEditCoalesce = false
  panel.inputScrollTop = 0
  panel.mouseSelecting = false
  panel.hasDesiredCaretX = false
  panel.layoutValid = false
  panel.ensureInputLayout()
  panel.ensureCaretVisible()

proc sendCurrentMessage*(panel: AIPanel) =
  let text = panel.inputText.strip()
  if text.len == 0:
    return
  panel.messages.add(ChatMessage(role: "user", content: text))
  # Prune oldest messages to bound memory growth.
  while panel.messages.len > MaxMessages:
    panel.messages.delete(0)
  panel.inputText = ""
  panel.compositionText = ""
  panel.cursorPos = 0
  panel.selectionStart = 0
  panel.selectionEnd = 0
  panel.cursorVisible = true
  panel.lastBlinkTick = getTicks()
  panel.resetInputEditingState()
  # Only auto-scroll to the new message if the user is already near the bottom.
  # If they scrolled up to read history, keep their position.
  if not panel.userScrolledUp:
    panel.scrollOffset = high(int)  ## Will be clamped to bottom during render
  panel.invalidateBubbleCache()
  if panel.onSend != nil:
    panel.onSend(text)
  # Context chips are per-message; cleared dismissals let them reappear for the
  # next prompt once the app syncs the current editor context.
  panel.clearContextDismissals()

proc clearChat*(panel: AIPanel) =
  panel.messages = @[]
  panel.invalidateBubbleCache()
  panel.scrollOffset = 0
  panel.isStreaming = false
  panel.inputText = ""
  panel.cursorPos = 0
  panel.selectionStart = 0
  panel.selectionEnd = 0
  panel.userScrolledUp = false
  panel.rightClickedMessageIndex = -1
  panel.dismissedContext.setLen(0)
  panel.resetInputEditingState()

proc appendText*(panel: AIPanel, chunk: string) =
  panel.isStreaming = true
  if panel.messages.len == 0 or panel.messages[^1].role != "assistant":
    panel.messages.add(ChatMessage(role: "assistant", content: chunk, segments: markdownToSegments(chunk)))
  else:
    panel.messages[^1].content &= chunk
    panel.messages[^1].segments = markdownToSegments(panel.messages[^1].content)
  panel.invalidateBubbleCache()
  if not panel.userScrolledUp:
    panel.scrollOffset = high(int)  ## Will be clamped to bottom during render
    panel.invalidateBubbleCache()

proc appendThinking*(panel: AIPanel, chunk: string) =
  ## Append a thinking/reasoning chunk to the current (or a new) assistant
  ## message. Thinking content is stored separately and rendered muted, so it
  ## never merges into the response text.
  panel.isStreaming = true
  if panel.messages.len == 0 or panel.messages[^1].role != "assistant":
    panel.messages.add(ChatMessage(role: "assistant", content: "", thinking: chunk))
  else:
    panel.messages[^1].thinking &= chunk
  panel.invalidateBubbleCache()
  if not panel.userScrolledUp:
    panel.scrollOffset = high(int)  ## Will be clamped to bottom during render

proc finalizeMessage*(panel: AIPanel) =
  panel.isStreaming = false

proc lastMessageContent*(panel: AIPanel): string =
  if panel.messages.len > 0:
    panel.messages[^1].content
  else:
    ""

proc copyLastAssistantMessage*(panel: AIPanel): bool =
  ## Copy the last assistant message to the clipboard.
  for i in countdown(panel.messages.high, 0):
    if panel.messages[i].role == "assistant":
      putClipboardText(panel.messages[i].content)
      return true
  return false

proc copyMessageAt*(panel: AIPanel, index: int): bool =
  if index >= 0 and index < panel.messages.len:
    putClipboardText(panel.messages[index].content)
    return true
  return false


proc hardBreakToken(word: string, font: Font, maxW: int): seq[tuple[text: string, width: int]] =
  ## Split an overlong token at UTF-8 rune boundaries so each piece fits maxW
  ## whenever a single rune fits. Never slices mid-rune (invalid UTF-8 measures
  ## as width 0 in Core Text).
  result = @[]
  if word.len == 0:
    return
  let limitW = max(1, maxW)
  var pos = 0
  var current = ""
  var currentW = 0
  while pos < word.len:
    let nb = nextRuneBoundary(word, pos)
    let piece = word[pos ..< nb]
    let pieceW = max(0, font.measureText(piece).w)
    if current.len > 0 and currentW + pieceW > limitW:
      result.add((current, currentW))
      current = ""
      currentW = 0
    current.add(piece)
    currentW += pieceW
    pos = nb
  if current.len > 0:
    result.add((current, currentW))

proc wrapCodeLine(rawLine: string, font: Font, limitW: int): seq[string] =
  ## Wrap a code line without collapsing leading or repeated spaces.
  let expanded = rawLine.replace("\t", "    ")
  var current = ""
  var currentW = 0
  var pos = 0
  while pos < expanded.len:
    let nb = nextRuneBoundary(expanded, pos)
    let piece = expanded[pos ..< nb]
    let pieceW = max(0, font.measureText(piece).w)
    if current.len > 0 and currentW + pieceW > limitW:
      result.add(current)
      current = ""
      currentW = 0
    current.add(piece)
    currentW += pieceW
    pos = nb
  result.add(current)

proc wrapTextToWidth*(text: string, font: Font, maxW: int, preserveSpaces: bool = false): seq[string] =
  ## Word-wrap prose at spaces and hard-break long URLs/CJK runs at rune
  ## boundaries. With `preserveSpaces`, wraps by rune width without dropping
  ## leading or repeated spaces (for code).
  if maxW <= 0:
    return @[text]
  if text.len == 0:
    return @[""]
  let limitW = max(1, maxW)
  let spaceW = max(0, font.measureText(" ").w)
  for rawLine in text.split('\n'):
    if preserveSpaces:
      for line in wrapCodeLine(rawLine, font, limitW):
        result.add(line)
      continue
    var currentLine = ""
    var currentLineW = 0
    var hasPendingSpace = false
    var i = 0
    while i < rawLine.len:
      if rawLine[i] in {' ', '\t'}:
        if currentLine.len > 0:
          hasPendingSpace = true
        while i < rawLine.len and rawLine[i] in {' ', '\t'}:
          inc i
      else:
        let wordStart = i
        while i < rawLine.len and rawLine[i] notin {' ', '\t'}:
          inc i
        let word = rawLine[wordStart ..< i]
        let wordW = max(0, font.measureText(word).w)
        if wordW <= limitW:
          let spaceNeeded = if currentLine.len > 0 and hasPendingSpace: spaceW else: 0
          if currentLine.len > 0 and currentLineW + spaceNeeded + wordW > limitW:
            result.add(currentLine)
            currentLine = ""
            currentLineW = 0
          if currentLine.len > 0 and spaceNeeded > 0:
            currentLine.add(' ')
            currentLineW += spaceNeeded
          currentLine.add(word)
          currentLineW += wordW
        else:
          if currentLine.len > 0:
            result.add(currentLine)
            currentLine = ""
            currentLineW = 0
          let chunks = hardBreakToken(word, font, limitW)
          for idx, chunk in chunks:
            if idx < chunks.high:
              result.add(chunk.text)
            else:
              currentLine = chunk.text
              currentLineW = chunk.width
        hasPendingSpace = false
    result.add(currentLine)

proc wrapMdSegments*(segments: seq[MdSegment], font, codeFont: Font, maxW: int): seq[MdLine] =
  ## Flatten markdown segments into visual lines whose text and prefix offsets
  ## fit inside `maxW` of inner bubble width.
  if maxW <= 0:
    return @[]

  let cFont = if codeFont.int != 0: codeFont else: font
  let fm = font.getFontMetrics()
  let codeLineH = max(fm.lineHeight, cFont.getFontMetrics().lineHeight)
  let limitW = max(1, maxW)

  var lines: seq[MdLine]
  var currentLine = MdLine(lineHeight: fm.lineHeight)
  var currentLineW = 0
  var pendingSpace = ""

  proc flushLine() =
    if currentLine.chunks.len > 0 or currentLine.isRule:
      lines.add(currentLine)
    currentLine = MdLine(lineHeight: fm.lineHeight)
    currentLineW = 0
    pendingSpace = ""

  proc appendStyledRun(kind: MdSegmentKind; text: string; width: int; url: string) =
    if text.len == 0:
      return
    if currentLine.chunks.len > 0 and
       currentLine.chunks[^1].kind == kind and currentLine.chunks[^1].url == url:
      currentLine.chunks[^1].text.add(text)
    else:
      currentLine.chunks.add(MdChunk(kind: kind, text: text, url: url))
    currentLineW += width

  proc appendInlineChunk(kind: MdSegmentKind; text, url: string) =
    let cf = if kind == mskCode: cFont else: font
    var i = 0
    while i < text.len:
      if text[i] in {' ', '\t'}:
        let spaceStart = i
        while i < text.len and text[i] in {' ', '\t'}:
          inc i
        if currentLine.chunks.len > 0:
          pendingSpace = text[spaceStart ..< i]
      else:
        let wordStart = i
        while i < text.len and text[i] notin {' ', '\t'}:
          inc i
        let word = text[wordStart ..< i]
        let wordW = max(0, cf.measureText(word).w)
        if wordW <= limitW:
          var includeSpace = currentLine.chunks.len > 0 and pendingSpace.len > 0
          # Spaces render in the UI font as plain chunks so they never merge
          # into inline code or link pills.
          var spaceW = if includeSpace: max(0, font.measureText(pendingSpace).w) else: 0
          if currentLine.chunks.len > 0 and currentLineW + spaceW + wordW > limitW:
            flushLine()
            includeSpace = false
            spaceW = 0
          if includeSpace:
            appendStyledRun(mskText, pendingSpace, spaceW, "")
          appendStyledRun(kind, word, wordW, url)
          pendingSpace = ""
        else:
          flushLine()
          let pieces = hardBreakToken(word, cf, limitW)
          for idx, piece in pieces:
            appendStyledRun(kind, piece.text, piece.width, url)
            if idx < pieces.high:
              flushLine()
          pendingSpace = ""

  for s in segments:
    case s.kind
    of mskBreak:
      flushLine()
    of mskRule:
      flushLine()
      lines.add(MdLine(isRule: true, lineHeight: fm.lineHeight))
    of mskHeading:
      flushLine()
      for line in wrapTextToWidth(s.text, font, maxW):
        var l = MdLine(level: s.level, lineHeight: fm.lineHeight)
        l.chunks.add(MdChunk(kind: mskHeading, text: line))
        lines.add(l)
    of mskCodeBlock:
      flushLine()
      for line in wrapTextToWidth(s.text, cFont, maxW, preserveSpaces = true):
        var l = MdLine(codeBg: true, lineHeight: codeLineH)
        l.chunks.add(MdChunk(kind: mskCodeBlock, text: line))
        lines.add(l)
    of mskBlockquote:
      flushLine()
      # Text starts at indent + 8 (left bar + gap); wrap inside what remains.
      let indent = min(max(0, s.level) * 12, max(0, maxW - 16))
      let availW = max(1, maxW - indent - 8)
      for line in wrapTextToWidth(s.text, font, availW):
        var l = MdLine(leftBar: true, indent: indent, lineHeight: fm.lineHeight)
        l.chunks.add(MdChunk(kind: mskBlockquote, text: line))
        lines.add(l)
    of mskListItem:
      flushLine()
      let indent = min(max(0, s.level) * 12, max(0, maxW - 8))
      let availW = max(1, maxW - indent)
      for line in wrapTextToWidth(s.text, font, availW):
        var l = MdLine(indent: indent, lineHeight: fm.lineHeight)
        l.chunks.add(MdChunk(kind: mskListItem, text: line))
        lines.add(l)
    of mskText, mskStrong, mskEm, mskCode, mskLink:
      appendInlineChunk(s.kind, s.text, s.url)

  flushLine()
  result = lines

proc replaceSelection(panel: AIPanel, text: string, coalesce: bool = false) =
  pushUndo(panel, coalesce)
  if panel.selectionStart < panel.selectionEnd:
    panel.inputText = panel.inputText[0..<panel.selectionStart] & text &
                      panel.inputText[panel.selectionEnd..^1]
    panel.cursorPos = panel.selectionStart + text.len
  else:
    if panel.cursorPos < panel.inputText.len:
      panel.inputText = panel.inputText[0..<panel.cursorPos] & text &
                        panel.inputText[panel.cursorPos..^1]
    else:
      panel.inputText.add(text)
    panel.cursorPos = panel.cursorPos + text.len
  panel.selectionStart = panel.cursorPos
  panel.selectionEnd = panel.cursorPos
  panel.compositionText = ""
  panel.resetInputBlink()
  panel.inputEdited()

proc selectionAnchor(panel: AIPanel): int =
  if panel.selectionStart < panel.selectionEnd:
    if panel.cursorPos <= panel.selectionStart: panel.selectionEnd
    else: panel.selectionStart
  else:
    panel.cursorPos

proc setCaretPosition(panel: AIPanel, pos: int, extendSelection: bool = false) =
  let target = clamp(pos, 0, panel.inputText.len)
  if extendSelection:
    let anchor = panel.selectionAnchor()
    panel.selectionStart = min(anchor, target)
    panel.selectionEnd = max(anchor, target)
    panel.cursorPos = target
  else:
    panel.cursorPos = target
    panel.selectionStart = target
    panel.selectionEnd = target
  panel.hasDesiredCaretX = false
  panel.lastEditCoalesce = false
  panel.resetInputBlink()
  panel.ensureCaretVisible()

proc hasInputSelection*(panel: AIPanel): bool =
  panel.selectionStart < panel.selectionEnd

proc selectAllInput*(panel: AIPanel) =
  panel.selectionStart = 0
  panel.selectionEnd = panel.inputText.len
  panel.cursorPos = panel.inputText.len
  panel.lastEditCoalesce = false
  panel.hasDesiredCaretX = false
  panel.resetInputBlink()

proc deleteInputSelection(panel: AIPanel, coalesce: bool = false): bool =
  if panel.selectionStart >= panel.selectionEnd:
    return false
  pushUndo(panel, coalesce)
  let startPos = panel.selectionStart
  panel.inputText = panel.inputText[0..<panel.selectionStart] &
                    panel.inputText[panel.selectionEnd..^1]
  panel.cursorPos = startPos
  panel.selectionStart = startPos
  panel.selectionEnd = startPos
  panel.lastEditCoalesce = false
  panel.resetInputBlink()
  panel.inputEdited()
  true

proc copyInputSelection*(panel: AIPanel): bool =
  if panel.selectionStart >= panel.selectionEnd:
    return false
  putClipboardText(panel.inputText[panel.selectionStart ..< panel.selectionEnd])
  true

proc cutInputSelection*(panel: AIPanel): bool =
  if not panel.copyInputSelection():
    return false
  discard panel.deleteInputSelection(coalesce = false)
  true

proc cleanClipboardText(text: string): string =
  result = text
  while result.len > 0 and result[^1] == '\0':
    result.setLen(result.len - 1)
  result = result.replace("\r\n", "\n").replace("\r", "\n")

proc pasteInputFromClipboard*(panel: AIPanel): bool =
  var cleanText = cleanClipboardText(getClipboardText())
  if cleanText.len == 0:
    return false
  let selectedLen = max(0, panel.selectionEnd - panel.selectionStart)
  let room = MaxInputLen - (panel.inputText.len - selectedLen)
  if room <= 0:
    return false
  if cleanText.len > room:
    var cut = room
    while cut > 0 and cut < cleanText.len and
          (ord(cleanText[cut]) and 0xC0) == 0x80:
      dec cut
    cleanText = cleanText[0 ..< cut]
  if cleanText.len == 0:
    return false
  panel.replaceSelection(cleanText, coalesce = false)
  true

proc wordBoundaryLeft(text: string, pos: int): int =
  ## Move left over one word: first skip spaces, then skip word characters.
  var p = clamp(pos, 0, text.len)
  while p > 0 and text[prevRuneBoundary(text, p)] in {' ', '\n'}:
    p = prevRuneBoundary(text, p)
  while p > 0:
    let prev = prevRuneBoundary(text, p)
    if text[prev] in {' ', '\n'}:
      break
    p = prev
  p

proc wordBoundaryRight(text: string, pos: int): int =
  ## Move right over one word: first skip spaces, then skip word characters.
  var p = clamp(pos, 0, text.len)
  while p < text.len:
    let nb = nextRuneBoundary(text, p)
    if text[p] notin {' ', '\n'}:
      break
    p = nb
  while p < text.len:
    let nb = nextRuneBoundary(text, p)
    if text[p] in {' ', '\n'}:
      break
    p = nb
  p

proc cancelMouseSelection*(panel: AIPanel) =
  panel.mouseSelecting = false

proc isSelectingWithMouse*(panel: AIPanel): bool =
  panel.mouseSelecting

proc handleKey*(panel: AIPanel, e: Event): bool =
  if e.kind != KeyDownEvent:
    return false
  panel.ensureInputLayout()
  let cmdMod = CtrlPressed in e.mods or GuiPressed in e.mods
  let shift = ShiftPressed in e.mods
  let alt = AltPressed in e.mods
  let wordMod = CtrlPressed in e.mods or AltPressed in e.mods

  case e.key
  of KeyEnter:
    if shift:
      if panel.inputText.len >= MaxInputLen:
        return true
      panel.replaceSelection("\n", coalesce = false)
      return true
    else:
      panel.sendCurrentMessage()
      return true
  of KeyEsc:
    if panel.focused:
      panel.focused = false
      panel.mouseSelecting = false
      panel.compositionText = ""
      return true
    return false
  of KeyA:
    if cmdMod and not alt and not shift:
      panel.selectAllInput()
      return true
    return false
  of KeyZ:
    if cmdMod and not alt:
      if shift:
        discard panel.redoInput()
      else:
        discard panel.undoInput()
      return true
    return false
  of KeyY:
    if cmdMod and not alt:
      discard panel.redoInput()
      return true
    return false
  of KeyBackspace:
    if panel.deleteInputSelection():
      return true
    if wordMod and not cmdMod:
      let startPos = wordBoundaryLeft(panel.inputText, panel.cursorPos)
      if startPos < panel.cursorPos:
        pushUndo(panel, coalesce = false)
        panel.inputText = panel.inputText[0..<startPos] &
                          panel.inputText[panel.cursorPos..^1]
        panel.cursorPos = startPos
        panel.selectionStart = startPos
        panel.selectionEnd = startPos
        panel.resetInputBlink()
        panel.inputEdited()
      return true
    if panel.cursorPos > 0:
      let startPos = prevRuneBoundary(panel.inputText, panel.cursorPos)
      pushUndo(panel, coalesce = true)
      panel.inputText = panel.inputText[0..<startPos] &
                        panel.inputText[panel.cursorPos..^1]
      panel.cursorPos = startPos
      panel.selectionStart = startPos
      panel.selectionEnd = startPos
      panel.resetInputBlink()
      panel.inputEdited()
      return true
    return true
  of KeyDelete:
    if panel.deleteInputSelection():
      return true
    if wordMod and not cmdMod:
      let endPos = wordBoundaryRight(panel.inputText, panel.cursorPos)
      if endPos > panel.cursorPos:
        pushUndo(panel, coalesce = false)
        panel.inputText = panel.inputText[0..<panel.cursorPos] &
                          panel.inputText[endPos..^1]
        panel.resetInputBlink()
        panel.inputEdited()
      return true
    if panel.cursorPos < panel.inputText.len:
      let endPos = nextRuneBoundary(panel.inputText, panel.cursorPos)
      pushUndo(panel, coalesce = true)
      panel.inputText = panel.inputText[0..<panel.cursorPos] &
                        panel.inputText[endPos..^1]
      panel.resetInputBlink()
      panel.inputEdited()
      return true
    return true
  of KeyLeft:
    if shift:
      var p = panel.cursorPos
      if wordMod:
        p = wordBoundaryLeft(panel.inputText, p)
      elif p > 0:
        p = prevRuneBoundary(panel.inputText, p)
        p = normalizeCaretLeft(panel.inputLayout, p)
      panel.setCaretPosition(p, extendSelection = true)
      return true
    if panel.hasInputSelection():
      panel.setCaretPosition(panel.selectionStart)
      return true
    if wordMod:
      let p = wordBoundaryLeft(panel.inputText, panel.cursorPos)
      if p != panel.cursorPos:
        panel.setCaretPosition(p)
      else:
        panel.lastEditCoalesce = false
        panel.resetInputBlink()
      return true
    if panel.cursorPos > 0:
      var p = prevRuneBoundary(panel.inputText, panel.cursorPos)
      p = normalizeCaretLeft(panel.inputLayout, p)
      panel.setCaretPosition(p)
      return true
    panel.lastEditCoalesce = false
    return true
  of KeyRight:
    if shift:
      var p = panel.cursorPos
      if wordMod:
        p = wordBoundaryRight(panel.inputText, p)
      elif p < panel.inputText.len:
        p = nextRuneBoundary(panel.inputText, p)
        p = normalizeCaretRight(panel.inputLayout, p)
      panel.setCaretPosition(p, extendSelection = true)
      return true
    if panel.hasInputSelection():
      panel.setCaretPosition(panel.selectionEnd)
      return true
    if wordMod:
      let p = wordBoundaryRight(panel.inputText, panel.cursorPos)
      if p != panel.cursorPos:
        panel.setCaretPosition(p)
      else:
        panel.lastEditCoalesce = false
        panel.resetInputBlink()
      return true
    if panel.cursorPos < panel.inputText.len:
      var p = nextRuneBoundary(panel.inputText, panel.cursorPos)
      p = normalizeCaretRight(panel.inputLayout, p)
      panel.setCaretPosition(p)
      return true
    panel.lastEditCoalesce = false
    return true
  of KeyUp, KeyDown:
    let (curLine, curX) = caretVisualPos(panel.inputLayout, panel.cursorPos,
                                         panel.layoutFont)
    let desired = if panel.hasDesiredCaretX: panel.desiredCaretX else: curX
    var targetLine = curLine
    if e.key == KeyUp:
      if curLine > 0: targetLine = curLine - 1
    else:
      if curLine < panel.inputLayout.lines.len - 1: targetLine = curLine + 1
    if targetLine == curLine:
      panel.desiredCaretX = desired
      panel.hasDesiredCaretX = true
      return true
    let line = panel.inputLayout.lines[targetLine]
    let rel = byteOffsetAtX(line.text, panel.layoutFont, desired)
    panel.setCaretPosition(line.startByte + rel, extendSelection = shift)
    panel.desiredCaretX = desired
    panel.hasDesiredCaretX = true
    return true
  of KeyHome:
    let (curLine, _) = caretLocation(panel.inputLayout, panel.cursorPos)
    var target = 0
    if cmdMod or alt:
      target = 0
    elif curLine < panel.inputLayout.lines.len:
      target = panel.inputLayout.lines[curLine].startByte
    panel.setCaretPosition(target, extendSelection = shift)
    return true
  of KeyEnd:
    let (curLine, _) = caretLocation(panel.inputLayout, panel.cursorPos)
    var target = panel.inputText.len
    if not cmdMod and not alt:
      if curLine < panel.inputLayout.lines.len:
        target = panel.inputLayout.lines[curLine].endByte
    panel.setCaretPosition(target, extendSelection = shift)
    return true
  of KeyV:
    if cmdMod and not alt and not shift:
      discard panel.pasteInputFromClipboard()
      return true
    return false
  of KeyC:
    if cmdMod and not alt:
      if shift:
        discard panel.copyLastAssistantMessage()
      else:
        discard panel.copyInputSelection()
      return true
    return false
  of KeyX:
    if cmdMod and not alt and not shift:
      discard panel.cutInputSelection()
      return true
    return false
  of KeyPeriod:
    if cmdMod and panel.isStreaming:
      if panel.onStop != nil:
        panel.onStop()
      return true
    return false
  else:
    discard
  false

proc handlePasteViaTextInput*(panel: AIPanel, text: string): bool =
  ## Handle paste from the OS clipboard, typically delivered as a TextInput event
  ## with the full clipboard content. Bypasses the character-by-character handling
  ## that would otherwise break on multi-line or large pastes.
  if not panel.focused:
    return false
  if text.len == 0:
    return false
  var cleanText = cleanClipboardText(text)
  if cleanText.len == 0:
    return false
  # Enforce input length limit
  let selectedLen = max(0, panel.selectionEnd - panel.selectionStart)
  let room = MaxInputLen - (panel.inputText.len - selectedLen)
  if room <= 0:
    return true
  if cleanText.len > room:
    var cut = room
    while cut > 0 and cut < cleanText.len and
          (ord(cleanText[cut]) and 0xC0) == 0x80:
      dec cut
    cleanText = cleanText[0 ..< cut]
  if cleanText.len == 0:
    return true
  panel.replaceSelection(cleanText, coalesce = false)
  return true

proc handleTextInput*(panel: AIPanel, e: Event): bool =
  if not panel.focused:
    return false
  if e.kind != TextInputEvent:
    return false
  if e.text.len == 0:
    return false
  var text = ""
  for c in e.text:
    if c == '\0': break
    text.add(c)
  if text.len == 0 or text == "\b" or text == "\x7F":
    return false  # Backspace handled in handleKey

  # Detect paste-like input: multi-character text arriving via TextInput.
  # Route through the bulk paste handler to avoid issues with newlines/large text.
  # A single multi-byte rune (e.g. CJK) is regular typing, not a paste.
  if text.len > 1:
    if nextRuneBoundary(text, 0) == text.len:
      let selectedLen = max(0, panel.selectionEnd - panel.selectionStart)
      if panel.inputText.len - selectedLen + text.len > MaxInputLen:
        return false
      panel.replaceSelection(text, coalesce = not panel.hasInputSelection())
      return true
    return panel.handlePasteViaTextInput(text)

  # Enforce input length limit to prevent pathological input.
  let selectedLen = max(0, panel.selectionEnd - panel.selectionStart)
  if panel.inputText.len - selectedLen + text.len > MaxInputLen:
    return false
  panel.replaceSelection(text, coalesce = not panel.hasInputSelection())
  return true

proc caretPosAt(panel: AIPanel, bounds: Rect, x, y: int): int =
  let field = panel.inputFieldBounds(bounds)
  let localX = x - (field.x + InputPaddingX)
  let localY = y - (field.y + InputPaddingY)
  posFromPoint(panel.inputLayout, panel.layoutFont, localX, localY,
               panel.lastLineHeight, panel.inputScrollTop)

proc prepareInputContextClick*(panel: AIPanel, bounds: Rect, x, y: int) =
  ## Move the caret to a right-click point inside the composer unless the click
  ## lands inside the current selection.
  panel.ensureInputLayout()
  let pos = panel.caretPosAt(bounds, x, y)
  panel.focused = true
  if panel.hasInputSelection() and
     pos >= panel.selectionStart and pos <= panel.selectionEnd:
    return
  panel.cursorPos = pos
  panel.selectionStart = pos
  panel.selectionEnd = pos
  panel.hasDesiredCaretX = false
  panel.lastEditCoalesce = false
  panel.resetInputBlink()
  panel.ensureCaretVisible()

proc handleMouse*(panel: AIPanel, e: Event, bounds: Rect): bool =
  panel.ensureInputLayout()
  if e.kind == MouseDownEvent:
    let area = panel.inputAreaBounds(bounds)
    let field = panel.inputFieldBounds(bounds)
    let tool = panel.toolbarLayout(bounds)
    let headerBtns = headerButtonRects(bounds)

    # Send/Stop button: inside input box, bottom-right overflow
    let sendBtnBounds = sendButtonBounds(field)
    if e.button == LeftButton and sendBtnBounds.contains(point(e.x, e.y)):
      if panel.isStreaming:
        if panel.onStop != nil:
          panel.onStop()
      else:
        panel.sendCurrentMessage()
      return true

    # Header: New Chat (left button) and agent menu (right button).
    if e.button == LeftButton and headerBtns.newChat.contains(point(e.x, e.y)):
      if panel.onNewChat != nil:
        panel.onNewChat()
      elif panel.onNewSession != nil:
        panel.onNewSession()
      return true
    if e.button == LeftButton and headerBtns.agent.contains(point(e.x, e.y)):
      if panel.onAgentMenu != nil:
        panel.onAgentMenu(e.x, e.y)
      return true

    # Clickable agent / model identity text in the header.
    if e.button == LeftButton:
      if panel.headerModelRect.w > 0 and
         panel.headerModelRect.contains(point(e.x, e.y)) and panel.showModelControls:
        if panel.onModelMenu != nil:
          panel.onModelMenu(e.x, e.y)
        return true
      if panel.headerAgentRect.w > 0 and
         panel.headerAgentRect.contains(point(e.x, e.y)):
        if panel.onAgentMenu != nil:
          panel.onAgentMenu(e.x, e.y)
        return true

    # Context chip close buttons (and chip body consumes the click).
    if e.button == LeftButton:
      let closeIdx = panel.contextChipCloseAt(e.x, e.y)
      if closeIdx >= 0:
        panel.dismissContextChip(closeIdx)
        return true
      if panel.contextChipBodyAt(e.x, e.y) >= 0:
        return true

    # Responsive toolbar controls.
    if tool.showModel and e.button == LeftButton:
      if tool.modelBtn.contains(point(e.x, e.y)):
        if panel.onModelMenu != nil:
          panel.onModelMenu(e.x, e.y)
        return true
      if tool.showPlan and tool.planBtn.contains(point(e.x, e.y)):
        if panel.onPlanModeToggle != nil:
          panel.onPlanModeToggle()
        return true
      if tool.showReasoning and tool.reasoningBtn.contains(point(e.x, e.y)):
        if panel.onVariantsMenu != nil:
          panel.onVariantsMenu(e.x, e.y)
        return true
      if tool.showMore and tool.moreBtn.contains(point(e.x, e.y)):
        if panel.onMoreMenu != nil:
          panel.onMoreMenu(e.x, e.y)
        return true

    if e.button == LeftButton and field.contains(point(e.x, e.y)):
      panel.focused = true
      panel.lastEditCoalesce = false
      let pos = panel.caretPosAt(bounds, e.x, e.y)
      if e.clicks >= 3:
        let (lineStart, lineEnd) = paragraphBoundsAt(panel.inputText, pos)
        panel.selectionStart = lineStart
        panel.selectionEnd = lineEnd
        panel.cursorPos = lineEnd
        panel.mouseSelecting = false
      elif e.clicks >= 2:
        let (wordStart, wordEnd) = wordBoundsAt(panel.inputText, pos)
        panel.selectionStart = wordStart
        panel.selectionEnd = wordEnd
        panel.cursorPos = wordEnd
        panel.mouseSelecting = false
      else:
        panel.mouseSelecting = true
        panel.mouseSelAnchor = pos
        panel.cursorPos = pos
        panel.selectionStart = pos
        panel.selectionEnd = pos
      panel.hasDesiredCaretX = false
      panel.resetInputBlink()
      panel.ensureCaretVisible()
      return true

    let inputContentTop = area.y
    if e.y >= inputContentTop:
      panel.focused = true
      panel.cursorVisible = true
      panel.lastBlinkTick = getTicks()
    else:
      # Clicking messages area defocuses input but does not steal panel focus
      panel.focused = false
    return true

  if e.kind == MouseMoveEvent:
    if panel.mouseSelecting:
      let pos = panel.caretPosAt(bounds, e.x, e.y)
      panel.selectionStart = min(panel.mouseSelAnchor, pos)
      panel.selectionEnd = max(panel.mouseSelAnchor, pos)
      panel.cursorPos = pos
      panel.resetInputBlink()
      panel.ensureCaretVisible()
      return true
    let field = panel.inputFieldBounds(bounds)
    let tool = panel.toolbarLayout(bounds)
    let headerBtns = headerButtonRects(bounds)
    let pt = point(e.x, e.y)
    panel.hoverNewChat = headerBtns.newChat.contains(pt)
    panel.hoverAgentMenu = headerBtns.agent.contains(pt)
    panel.hoverAgentIdentity = panel.headerAgentRect.w > 0 and panel.headerAgentRect.contains(pt)
    panel.hoverModelIdentity = panel.headerModelRect.w > 0 and panel.headerModelRect.contains(pt)
    panel.hoverModelMenu = tool.showModel and tool.modelBtn.contains(pt)
    panel.hoverPlanMode = tool.showPlan and tool.planBtn.contains(pt)
    panel.hoverVariants = tool.showReasoning and tool.reasoningBtn.contains(pt)
    panel.hoverMoreMenu = tool.showMore and tool.moreBtn.contains(pt)
    panel.hoverInput = e.y >= field.y - InputPaddingY
    panel.hoverSendButton = sendButtonBounds(field).contains(pt)
    panel.hoverContextChipClose = panel.contextChipCloseAt(e.x, e.y)
    return true

  if e.kind == MouseUpEvent:
    if panel.mouseSelecting:
      panel.mouseSelecting = false
      return true
    return false

  if e.kind == MouseWheelEvent:
    # Scroll the composer internally when it has overflow; otherwise scroll the
    # surrounding message list.
    if panel.hoverInput:
      let totalLines = panel.inputLayout.lines.len
      let visible = panel.visibleInputLines()
      if totalLines > visible:
        let oldTop = panel.inputScrollTop
        let maxTop = totalLines - visible
        let delta = clamp(int64(e.y), -100_000, 100_000)
        panel.inputScrollTop = int(clamp(int64(panel.inputScrollTop) -
                                         delta * InputScrollStep,
                                         0, int64(maxTop)))
        if panel.inputScrollTop != oldTop:
          return true
    let oldOffset = panel.scrollOffset
    # Avoid overflow when scrollOffset is the sentinel high(int) used before render clamping.
    var base = int64(panel.scrollOffset)
    if base >= int64(high(int)) - 1_000_000:
      base = int64(high(int)) - 1_000_000
    let wheelDelta = clamp(int64(e.y), -1_000_000, 1_000_000)
    let newOffset = base - wheelDelta * 20
    panel.scrollOffset = int(clamp(newOffset, 0, int64(high(int))))
    # userScrolledUp is determined at render time after clamping to content height
    if panel.scrollOffset != oldOffset:
      return true
  false

proc effectiveCodeFont(panel: AIPanel, fallback: Font): Font =
  if panel.codeFont.int != 0: panel.codeFont else: fallback

proc computeBubbleLayouts(panel: AIPanel, font: Font, bounds: Rect): seq[BubbleLayout] =
  let maxW = max(1, bounds.w - MessagePadding * 4)
  let cFont = panel.effectiveCodeFont(font)
  let fm = font.getFontMetrics()
  let textC = currentTheme.getColor(tcText)
  let bgColorAssistant = currentTheme.getColor(tcBackground)
  # Reuse cached layouts if messages, bounds, fonts, or theme haven't changed.
  if panel.cachedBubblesValid and
     panel.cachedBoundsW == bounds.w and
     panel.cachedLineHeight == fm.lineHeight and
     panel.cachedCodeFont == cFont and
     panel.cachedBgColor == bgColorAssistant:
    return panel.cachedBubbles
  var y = MessagePadding
  for i, msg in panel.messages:
    let isUser = msg.role == "user"
    let bgColor = if isUser: currentTheme.getColor(tcSurfaceHover) else: currentTheme.getColor(tcBackground)

    var lines: seq[MdLine]
    var totalH = 0
    # Thinking section (assistant only): codicon + label header, then muted body.
    var hasThinking = false
    var thinkingLines: seq[string]
    if not isUser and msg.thinking.len > 0:
      hasThinking = true
      totalH += fm.lineHeight  # header row drawn in render
      for tl in wrapTextToWidth(msg.thinking, font, max(1, maxW - ThinkingTextIndent)):
        thinkingLines.add(tl)
        totalH += fm.lineHeight
      # A blank separator line between thinking and the response.
      thinkingLines.add("")
      totalH += fm.lineHeight
    # Main content: assistant messages render parsed markdown segments; user
    # messages stay plain so bubbleTextColor applies uniformly.
    if msg.content.len > 0:
      if isUser:
        for wl in wrapTextToWidth(msg.content, font, maxW):
          var line = MdLine(lineHeight: fm.lineHeight)
          line.chunks.add(MdChunk(kind: mskText, text: wl))
          lines.add(line)
          totalH += line.lineHeight
      elif msg.segments.len > 0:
        for line in wrapMdSegments(msg.segments, font, cFont, maxW):
          lines.add(line)
          totalH += line.lineHeight
      else:
        for wl in wrapTextToWidth(msg.content, font, maxW):
          var line = MdLine(lineHeight: fm.lineHeight)
          line.chunks.add(MdChunk(kind: mskText, text: wl))
          lines.add(line)
          totalH += line.lineHeight
    elif isUser:
      # A user message always has content; guard against empty.
      discard
    else:
      # Assistant message with only thinking and no content yet: show a
      # placeholder so the bubble isn't zero-height while streaming.
      if hasThinking and msg.content.len == 0 and panel.isStreaming:
        discard  # thinking already gives height
      else:
        var line = MdLine(lineHeight: fm.lineHeight)
        line.chunks.add(MdChunk(kind: mskText, text: ""))
        lines.add(line)
        totalH += line.lineHeight

    let bubbleH = totalH + MessagePadding * 2
    let bubbleW = maxW + MessagePadding * 2
    let bubbleX = if isUser:
      bounds.x + bounds.w - bubbleW - MessagePadding
    else:
      bounds.x + MessagePadding

    result.add(BubbleLayout(
      x: bubbleX, y: y, w: bubbleW, h: bubbleH,
      textColor: textC,
      bgColor: bgColor,
      accentBar: isUser,
      lines: lines,
      hasThinking: hasThinking,
      thinkingLines: thinkingLines,
      messageIndex: i
    ))
    y += bubbleH + MessageGap

  # Update cache
  panel.cachedBubbles = result
  panel.cachedBoundsW = bounds.w
  panel.cachedLineHeight = fm.lineHeight
  panel.cachedCodeFont = cFont
  panel.cachedBgColor = bgColorAssistant
  panel.cachedContentHeight = if result.len > 0: result[^1].y + result[^1].h + MessageGap else: MessagePadding
  panel.cachedBubblesValid = true

proc messageIndexAt*(panel: AIPanel, y: int, font: Font, bounds: Rect): int =
  ## Return the message index at the given screen Y, or -1.
  let messagesBounds = panel.messagesAreaBounds(bounds)
  if y < messagesBounds.y or y >= messagesBounds.y + messagesBounds.h:
    return -1
  let layouts = computeBubbleLayouts(panel, font, bounds)
  let contentY = y - messagesBounds.y + panel.scrollOffset
  for bubble in layouts:
    if contentY >= bubble.y and contentY < bubble.y + bubble.h:
      return bubble.messageIndex
  return -1

proc truncateToWidth(text: string; font: Font; maxW: int): string =
  ## Fit `text` into `maxW`, cutting at a rune boundary and appending an ellipsis.
  if text.len == 0 or maxW <= 0:
    return ""
  if font.measureText(text).w <= maxW:
    return text
  const Ellipsis = "…"
  var cut = text.len
  while cut > 0:
    cut = prevRuneBoundary(text, cut)
    let candidate = text[0 ..< cut] & Ellipsis
    if font.measureText(candidate).w <= maxW:
      return candidate
  ""

proc intersectRects(a, b: Rect): Rect =
  let x0 = max(a.x, b.x)
  let y0 = max(a.y, b.y)
  let x1 = min(a.x + a.w, b.x + b.w)
  let y1 = min(a.y + a.h, b.y + b.h)
  rect(x0, y0, max(0, x1 - x0), max(0, y1 - y0))

proc chunkColor(kind: MdSegmentKind; isUser: bool; bubbleTextColor, textMuted, accentC: Color): Color =
  ## Choose a render color for a markdown chunk. User bubbles keep a single
  ## color so the accent background stays readable.
  if isUser:
    return bubbleTextColor
  case kind
  of mskStrong, mskHeading, mskLink:
    return accentC
  of mskEm, mskBlockquote:
    return textMuted
  else:
    return bubbleTextColor

proc render*(panel: AIPanel, font: Font, bounds: Rect) =
  let bg = currentTheme.getColor(tcSurface)
  let borderC = currentTheme.getColor(tcBorder)
  let textC = currentTheme.getColor(tcText)
  let textMuted = currentTheme.getColor(tcTextSecondary)
  let accentC = currentTheme.getColor(tcAccent)
  let headerBg = currentTheme.getColor(tcBackground)
  let bgHover = currentTheme.getColor(tcSurfaceHover)
  let fm = font.getFontMetrics()

  # Re-layout the composer before the message area is sized so auto-grow and
  # clipping stay in sync with what the mouse handlers see.
  let composerTextW = max(0, bounds.w - MessagePadding * 2 - InputPaddingX * 2 - InputRightGutter)
  panel.refreshInputLayout(font, composerTextW)

  # Panel background
  fillRect(bounds, bg)

  # Header
  fillRect(rect(bounds.x, bounds.y, bounds.w, HeaderHeight), headerBg)
  fillRect(rect(bounds.x, bounds.y + HeaderHeight - 1, bounds.w, 1), borderC)
  let headerBtns = headerButtonRects(bounds)
  panel.newChatBtnRect = headerBtns.newChat
  panel.agentBtnRect = headerBtns.agent
  let headerTextY = bounds.y + (HeaderHeight - fm.lineHeight) div 2
  let titleFont = styledFont(font, {FontStyle.bold})
  let titleText = "AI Chat"
  let titleW = titleFont.measureText(titleText).w
  let showTitle = bounds.w >= 240
  if showTitle:
    discard titleFont.drawText(bounds.x + 12, headerTextY, titleText, textC,
                               color(0, 0, 0, 0))

  # Clickable agent / model identity in the header. The subtitle is split at
  # the " — " separator: the agent part opens the agent menu, the model part
  # opens the model picker (built-in or ACP agent with model controls).
  panel.headerAgentRect = rect(0, 0, 0, 0)
  panel.headerModelRect = rect(0, 0, 0, 0)
  let identityX = bounds.x + (if showTitle: 12 + titleW + 12 else: 12)
  let identityRight = headerBtns.newChat.x - 8
  let identityMaxW = max(0, identityRight - identityX)
  if panel.subtitle.len > 0 and identityMaxW > 0:
    let sepIdx = panel.subtitle.find(" — ")
    let agentName = if sepIdx >= 0: panel.subtitle[0 ..< sepIdx] else: panel.subtitle
    let modelName = if sepIdx >= 0: panel.subtitle[sepIdx + 3 .. ^1] else: ""
    let agentPart = truncateToWidth(agentName, font, identityMaxW)
    var modelPart = ""
    var sepText = ""
    if agentPart.len > 0:
      let agentW = font.measureText(agentPart).w
      let sepW = font.measureText(" · ").w
      if modelName.len > 0 and identityMaxW - agentW - sepW > 0:
        let candidate = truncateToWidth(modelName, font, identityMaxW - agentW - sepW)
        if candidate.len > 0:
          modelPart = candidate
          sepText = " · "
      panel.headerAgentRect = rect(identityX, bounds.y, agentW, HeaderHeight)
      if modelPart.len > 0:
        let sepDrawnW = font.measureText(sepText).w
        let modelX = identityX + agentW + sepDrawnW
        panel.headerModelRect = rect(modelX, bounds.y,
                                     font.measureText(modelPart).w, HeaderHeight)
      if panel.hoverAgentIdentity:
        fillRect(panel.headerAgentRect, bgHover)
      if panel.hoverModelIdentity and panel.headerModelRect.w > 0:
        fillRect(panel.headerModelRect, bgHover)
      discard font.drawText(identityX, headerTextY, agentPart, textC,
                            color(0, 0, 0, 0))
      if modelPart.len > 0:
        let sepX = identityX + agentW
        discard font.drawText(sepX, headerTextY, sepText, textMuted,
                              color(0, 0, 0, 0))
        discard font.drawText(panel.headerModelRect.x, headerTextY, modelPart,
                              textMuted, color(0, 0, 0, 0))

  # Header buttons: New Chat (+) and agent menu (chevron).
  if panel.hoverNewChat:
    fillRect(headerBtns.newChat, bgHover)
  drawIconCentered(iiAdd, headerBtns.newChat)
  if panel.hoverAgentMenu:
    fillRect(headerBtns.agent, bgHover)
  drawIconCentered(iiChevronDown, headerBtns.agent)

  # Messages area
  let messagesBounds = panel.messagesAreaBounds(bounds)
  let messagesY = messagesBounds.y
  let messagesH = messagesBounds.h

  # Clip messages area
  setClipRect(messagesBounds)

  # Quiet keyboard hint at the bottom of an empty conversation.
  if panel.messages.len == 0 and not panel.isStreaming:
    let hint = truncateToWidth("Enter to send · Shift+Enter for new line",
                               font, max(0, messagesBounds.w - 32))
    discard font.drawText(messagesBounds.x + 16,
                          messagesY + messagesH - fm.lineHeight - 8,
                          hint, textMuted, color(0, 0, 0, 0))

  # Compute layouts
  let bubbles = computeBubbleLayouts(panel, font, bounds)

  # Compute total content height
  var contentHeight = panel.cachedContentHeight
  if panel.isStreaming:
    contentHeight += fm.lineHeight

  # Clamp scroll offset to content
  let maxScroll = max(0, contentHeight - messagesH)
  if panel.scrollOffset > maxScroll:
    panel.scrollOffset = maxScroll
  if panel.scrollOffset < 0:
    panel.scrollOffset = 0

  # Determine whether user has intentionally scrolled away from the bottom.
  panel.userScrolledUp = panel.scrollOffset < maxScroll

  # Render visible bubbles
  for bubble in bubbles:
    let drawY = messagesY + bubble.y - panel.scrollOffset
    if drawY + bubble.h > messagesY and drawY < messagesY + messagesH:
      fillRect(rect(bubble.x, drawY, bubble.w, bubble.h), bubble.bgColor)
      fillRect(rect(bubble.x, drawY, bubble.w, 1), borderC)
      fillRect(rect(bubble.x, drawY + bubble.h - 1, bubble.w, 1), borderC)
      fillRect(rect(bubble.x, drawY, 1, bubble.h), borderC)
      fillRect(rect(bubble.x + bubble.w - 1, drawY, 1, bubble.h), borderC)
      if bubble.accentBar:
        fillRect(rect(bubble.x + bubble.w - 4, drawY + 4, 3, bubble.h - 8), accentC)

      # Keep glyph overhangs and inline backgrounds inside this bubble and the
      # visible message viewport; restore the message clip before the next bubble.
      let bubbleClip = intersectRects(
        rect(bubble.x + 1, drawY + 1, max(0, bubble.w - 2), max(0, bubble.h - 2)),
        messagesBounds)
      setClipRect(bubbleClip)

      let isUser = panel.messages[bubble.messageIndex].role == "user"
      var lineY = drawY + MessagePadding
      # Thinking section: codicon + label header, then muted body lines.
      let cFont = panel.effectiveCodeFont(font)
      if bubble.hasThinking:
        drawIconCentered(iiHint, rect(bubble.x + MessagePadding, lineY,
                                     ThinkingIconSize, fm.lineHeight))
        discard font.drawText(bubble.x + MessagePadding + ThinkingTextIndent, lineY,
                              "Thinking", textMuted, color(0, 0, 0, 0))
        lineY += fm.lineHeight
      for line in bubble.thinkingLines:
        discard font.drawText(bubble.x + MessagePadding + ThinkingTextIndent, lineY, line, textMuted, color(0, 0, 0, 0))
        lineY += fm.lineHeight
      for line in bubble.lines:
        let lineH = if line.lineHeight > 0: line.lineHeight else: fm.lineHeight
        let lineX = bubble.x + MessagePadding + line.indent
        if line.isRule:
          let ruleY = lineY + lineH div 2
          fillRect(rect(lineX, ruleY, max(0, bubble.w - MessagePadding * 2 - line.indent), 1), borderC)
          lineY += lineH
          continue
        if line.codeBg:
          let bgW = max(0, bubble.w - MessagePadding * 2 - line.indent)
          fillRect(rect(lineX, lineY, bgW, lineH), bgHover)
        if line.leftBar:
          fillRect(rect(lineX, lineY, 3, lineH), textMuted)
        var chunkX = lineX + (if line.leftBar: 8 else: 0)
        for chunk in line.chunks:
          let c = chunkColor(chunk.kind, isUser, bubble.textColor, textMuted, accentC)
          let cf = if chunk.kind in {mskCode, mskCodeBlock}: cFont else: font
          let cw = cf.measureText(chunk.text).w
          if chunk.kind == mskCode and not line.codeBg:
            fillRect(rect(chunkX, lineY, cw, lineH), bgHover)
          discard cf.drawText(chunkX, lineY, chunk.text, c, color(0, 0, 0, 0))
          chunkX += cw
        lineY += lineH
      setClipRect(messagesBounds)

  # Streaming indicator: animated braille spinner that cycles over time.
  if panel.isStreaming:
    let indicatorY = messagesY + contentHeight - fm.lineHeight - panel.scrollOffset
    if indicatorY > messagesY and indicatorY < messagesY + messagesH:
      let ticks = getTicks()
      let frame = (ticks div 100) mod StreamingAnimFrames.len
      let spinner = StreamingAnimFrames[frame]
      discard font.drawText(bounds.x + MessagePadding, indicatorY, spinner, textMuted, color(0, 0, 0, 0))

  restoreState()

  # Input area: keep the area on the panel surface and inset the text field
  # (filled with headerBg below) so the composer edge reads without relying on
  # a 1px border alone.
  let areaBounds = panel.inputAreaBounds(bounds)
  let inputY = areaBounds.y
  fillRect(areaBounds, bg)
  fillRect(rect(bounds.x, inputY, bounds.w, 1), borderC)

  # Removable context chips above the composer (#57).
  panel.contextChipRects = contextChipRectsForRender(panel, bounds, font)
  for i, chip in panel.contextChips:
    if i >= panel.contextChipRects.len:
      break
    let chipRect = panel.contextChipRects[i]
    let closeRect = contextChipCloseRect(chipRect)
    let hoveredClose = panel.hoverContextChipClose == i
    fillRect(chipRect, headerBg)
    fillRect(rect(chipRect.x, chipRect.y, chipRect.w, 1), borderC)
    fillRect(rect(chipRect.x, chipRect.y + chipRect.h - 1, chipRect.w, 1), borderC)
    fillRect(rect(chipRect.x, chipRect.y, 1, chipRect.h), borderC)
    fillRect(rect(chipRect.x + chipRect.w - 1, chipRect.y, 1, chipRect.h), borderC)
    let labelMaxW = max(0, closeRect.x - (chipRect.x + ContextChipPadX) - 4)
    let label = truncateToWidth(chip.label, font, labelMaxW)
    let chipTextY = chipRect.y + (chipRect.h - fm.lineHeight) div 2
    discard font.drawText(chipRect.x + ContextChipPadX, chipTextY, label,
                          textMuted, color(0, 0, 0, 0))
    if hoveredClose:
      fillRect(closeRect, bgHover)
    let closeGlyph = "×"
    let glyphW = font.measureText(closeGlyph).w
    discard font.drawText(closeRect.x + (closeRect.w - glyphW) div 2,
                          closeRect.y + (closeRect.h - fm.lineHeight) div 2,
                          closeGlyph, if hoveredClose: textC else: textMuted,
                          color(0, 0, 0, 0))

  # Model selector dropdown above input box (built-in agent only). Controls
  # fold into the overflow menu when the panel is too narrow (#60).
  if panel.showModelControls:
    let tool = panel.toolbarLayout(bounds)
    if tool.showModel:
      let modelBtnBounds = tool.modelBtn
      let preset = panel.modelPreset.toLowerAscii()
      let modelLabel = case preset
        of "auto": "Auto"
        of "heavyweight": "Heavy"
        else: "Light"
      let modelName = if panel.activeModelName.len > 0:
          panel.activeModelName
        else:
          let sepIdx = panel.subtitle.find(" / ")
          if sepIdx >= 0: panel.subtitle[sepIdx + 3 .. ^1] else: ""
      let displayLabel = if panel.acpModelMode:
          if modelName.len > 0: modelName else: "Model"
        elif modelName.len > 0:
          modelName & " · " & modelLabel
        else:
          modelLabel
      let dotColor = if panel.acpModelMode:
          currentTheme.getColor(tcAccent)
        else:
          case preset
          of "auto": currentTheme.getColor(tcInfo)
          of "heavyweight": currentTheme.getColor(tcWarning)
          else: currentTheme.getColor(tcSuccess)
      let btnBg = if panel.hoverModelMenu: currentTheme.getColor(tcSurfaceHover) else: headerBg
      fillRect(modelBtnBounds, btnBg)
      let modelBtnBorderC = if panel.hoverModelMenu: accentC else: borderC
      fillRect(rect(modelBtnBounds.x, modelBtnBounds.y, modelBtnBounds.w, 1), modelBtnBorderC)
      fillRect(rect(modelBtnBounds.x, modelBtnBounds.y + modelBtnBounds.h - 1, modelBtnBounds.w, 1), modelBtnBorderC)
      fillRect(rect(modelBtnBounds.x, modelBtnBounds.y, 1, modelBtnBounds.h), modelBtnBorderC)
      fillRect(rect(modelBtnBounds.x + modelBtnBounds.w - 1, modelBtnBounds.y, 1, modelBtnBounds.h), modelBtnBorderC)
      let textY = modelBtnBounds.y + (modelBtnBounds.h - fm.lineHeight) div 2
      let dotCx = modelBtnBounds.x + 11
      let dotCy = modelBtnBounds.y + modelBtnBounds.h div 2
      fillRect(rect(dotCx - 2, dotCy - 2, 4, 4), dotColor)
      let sepX = modelBtnBounds.x + modelBtnBounds.w - 20
      let labelX = modelBtnBounds.x + 18
      let shownLabel = truncateToWidth(displayLabel, font,
                                       max(0, sepX - labelX - 4))
      discard font.drawText(labelX, textY, shownLabel, textC, color(0, 0, 0, 0))
      fillRect(rect(sepX, modelBtnBounds.y + 4, 1, modelBtnBounds.h - 8), borderC)
      drawIconCentered(iiChevronDown, rect(sepX + 2, modelBtnBounds.y, 16, modelBtnBounds.h))

    if tool.showPlan:
      let toggleBounds = tool.planBtn
      let toggleW = toggleBounds.w
      let toggleH = toggleBounds.h
      let halfW = toggleW div 2
      fillRect(toggleBounds, if panel.hoverPlanMode: currentTheme.getColor(tcSurfaceHover) else: headerBg)
      # Stronger active segment: accent-tinted fill plus accent underline so the
      # active mode is distinct from hover.
      let activeBg = color(accentC.r, accentC.g, accentC.b, 55)
      let activeRect = if panel.planMode:
          rect(toggleBounds.x, toggleBounds.y, halfW, toggleH)
        else:
          rect(toggleBounds.x + halfW, toggleBounds.y, toggleW - halfW, toggleH)
      fillRect(activeRect, activeBg)
      fillRect(rect(activeRect.x, activeRect.y + toggleH - 2, activeRect.w, 2), accentC)
      let toggleBorderC = if panel.hoverPlanMode: accentC else: borderC
      fillRect(rect(toggleBounds.x, toggleBounds.y, toggleBounds.w, 1), toggleBorderC)
      fillRect(rect(toggleBounds.x, toggleBounds.y + toggleBounds.h - 1, toggleBounds.w, 1), toggleBorderC)
      fillRect(rect(toggleBounds.x, toggleBounds.y, 1, toggleBounds.h), toggleBorderC)
      fillRect(rect(toggleBounds.x + toggleBounds.w - 1, toggleBounds.y, 1, toggleBounds.h), toggleBorderC)
      let pad = 4
      let labelY = toggleBounds.y + (toggleBounds.h - fm.lineHeight) div 2
      let activeFont = styledFont(font, {FontStyle.bold})
      let planLabel = "Plan"
      let buildLabel = "Build"
      let planLabelW = activeFont.measureText(planLabel).w
      let buildLabelW = activeFont.measureText(buildLabel).w
      let activeLabel = currentTheme.getColor(tcText)
      let leftFont = if panel.planMode: activeFont else: font
      let rightFont = if panel.planMode: font else: activeFont
      let leftLabelColor = if panel.planMode: activeLabel else: textMuted
      let rightLabelColor = if panel.planMode: textMuted else: activeLabel
      discard leftFont.drawText(toggleBounds.x + pad + (halfW - pad * 2 - planLabelW) div 2,
                                labelY, planLabel, leftLabelColor, color(0, 0, 0, 0))
      discard rightFont.drawText(toggleBounds.x + halfW + pad + (halfW - pad * 2 - buildLabelW) div 2,
                                 labelY, buildLabel, rightLabelColor, color(0, 0, 0, 0))

    if tool.showReasoning:
      let varBounds = tool.reasoningBtn
      let varBg = if panel.hoverVariants: currentTheme.getColor(tcSurfaceHover) else: headerBg
      fillRect(varBounds, varBg)
      let varBorderC = if panel.hoverVariants: accentC else: borderC
      fillRect(rect(varBounds.x, varBounds.y, varBounds.w, 1), varBorderC)
      fillRect(rect(varBounds.x, varBounds.y + varBounds.h - 1, varBounds.w, 1), varBorderC)
      fillRect(rect(varBounds.x, varBounds.y, 1, varBounds.h), varBorderC)
      fillRect(rect(varBounds.x + varBounds.w - 1, varBounds.y, 1, varBounds.h), varBorderC)
      let effLabel = capitalizeAscii(if panel.reasoningEffort.len > 0: panel.reasoningEffort else: "high")
      let varText = truncateToWidth("Reasoning: " & effLabel, font, max(0, varBounds.w - 8))
      let varTextW = font.measureText(varText).w
      let varLabelY = varBounds.y + (varBounds.h - fm.lineHeight) div 2
      discard font.drawText(varBounds.x + (varBounds.w - varTextW) div 2, varLabelY,
                            varText, if panel.hoverVariants: textC else: textMuted,
                            color(0, 0, 0, 0))

    if tool.showMore:
      let moreBounds = tool.moreBtn
      let moreBg = if panel.hoverMoreMenu: currentTheme.getColor(tcSurfaceHover) else: headerBg
      fillRect(moreBounds, moreBg)
      let moreBorderC = if panel.hoverMoreMenu: accentC else: borderC
      fillRect(rect(moreBounds.x, moreBounds.y, moreBounds.w, 1), moreBorderC)
      fillRect(rect(moreBounds.x, moreBounds.y + moreBounds.h - 1, moreBounds.w, 1), moreBorderC)
      fillRect(rect(moreBounds.x, moreBounds.y, 1, moreBounds.h), moreBorderC)
      fillRect(rect(moreBounds.x + moreBounds.w - 1, moreBounds.y, 1, moreBounds.h), moreBorderC)
      let dots = "..."
      let dotsW = font.measureText(dots).w
      let dotsY = moreBounds.y + (moreBounds.h - fm.lineHeight) div 2
      discard font.drawText(moreBounds.x + (moreBounds.w - dotsW) div 2, dotsY,
                            dots, if panel.hoverMoreMenu: textC else: textMuted,
                            color(0, 0, 0, 0))

  let inputBounds = panel.inputFieldBounds(bounds)
  # Darker inset field so it (and the send button inside it) stand out from the panel
  fillRect(inputBounds, headerBg)
  let inputBorderColor = if panel.focused: accentC else: borderC
  fillRect(rect(inputBounds.x, inputBounds.y, inputBounds.w, 1), inputBorderColor)
  fillRect(rect(inputBounds.x, inputBounds.y + inputBounds.h - 1, inputBounds.w, 1), inputBorderColor)
  fillRect(rect(inputBounds.x, inputBounds.y, 1, inputBounds.h), inputBorderColor)
  fillRect(rect(inputBounds.x + inputBounds.w - 1, inputBounds.y, 1, inputBounds.h), inputBorderColor)

  let textOriginX = inputBounds.x + InputPaddingX
  let textOriginY = inputBounds.y + InputPaddingY
  let lineH = fm.lineHeight

  # Clip composer content to the inset field so wrapped lines and the caret
  # never draw over the border, toolbar or send button.
  setClipRect(rect(inputBounds.x + 1, inputBounds.y + 1,
                   max(0, inputBounds.w - 2), max(0, inputBounds.h - 2)))

  if panel.inputText.len == 0:
    discard font.drawText(textOriginX, textOriginY, panel.placeholder, textMuted, color(0, 0, 0, 0))
  else:
    # Selection highlight behind text
    if panel.focused and panel.selectionStart < panel.selectionEnd:
      let selColor = currentTheme.getColor(tcSelection)
      let selBg = color(selColor.r, selColor.g, selColor.b, 120)
      for span in selectionSpans(panel.inputLayout, panel.selectionStart,
                                 panel.selectionEnd, font):
        let sx = textOriginX + span.x
        let sy = textOriginY + (span.line - panel.inputScrollTop) * lineH
        if sy + lineH > inputBounds.y and sy < inputBounds.y + inputBounds.h:
          fillRect(rect(sx, sy, max(2, span.w), lineH), selBg)
    let visible = panel.visibleInputLines()
    let firstLine = max(0, panel.inputScrollTop)
    let lastLine = min(panel.inputLayout.lines.len, firstLine + visible)
    for i in firstLine ..< lastLine:
      let line = panel.inputLayout.lines[i]
      let lineY = textOriginY + (i - firstLine) * lineH
      discard font.drawText(textOriginX, lineY, line.text, textC, color(0, 0, 0, 0))

  # Cursor blink and IME composition preview
  var blink = false
  var cursorLine = 0
  var cursorX = 0
  if panel.focused:
    let ticks = getTicks()
    if ticks - panel.lastBlinkTick > 500:
      panel.cursorVisible = not panel.cursorVisible
      panel.lastBlinkTick = ticks
    blink = panel.cursorVisible
    (cursorLine, cursorX) = caretVisualPos(panel.inputLayout, panel.cursorPos, font)
    if cursorLine >= panel.inputScrollTop and
       cursorLine < panel.inputScrollTop + panel.visibleInputLines():
      let drawCursorX = textOriginX + cursorX
      let drawCursorY = textOriginY + (cursorLine - panel.inputScrollTop) * lineH
      updateImeCaretRect(drawCursorX, drawCursorY, 2, lineH)
      if panel.compositionText.len > 0:
        let compW = max(2, font.measureText(panel.compositionText).w)
        let compBg = color(accentC.r, accentC.g, accentC.b, 55)
        fillRect(rect(drawCursorX, drawCursorY, compW, lineH), compBg)
        discard font.drawText(drawCursorX, drawCursorY, panel.compositionText,
                              textC, color(0, 0, 0, 0))
        fillRect(rect(drawCursorX, drawCursorY + lineH - 2, compW, 2), accentC)

  if panel.focused and blink:
    if cursorLine >= panel.inputScrollTop and
       cursorLine < panel.inputScrollTop + panel.visibleInputLines():
      let drawCursorX = textOriginX + cursorX
      let drawCursorY = textOriginY + (cursorLine - panel.inputScrollTop) * lineH
      fillRect(rect(drawCursorX, drawCursorY, 2, lineH), textC)

  restoreState()

  # Send/stop button: inside input box at bottom-right, overflowing the border
  let sendBtnBounds = sendButtonBounds(inputBounds)
  let sendBtnBg = if panel.hoverSendButton: currentTheme.getColor(tcSurfaceHover) else: currentTheme.getColor(tcSurface)
  fillRect(sendBtnBounds, sendBtnBg)
  let sendBtnBorderC = if panel.hoverSendButton: currentTheme.getColor(tcTextSecondary) else: currentTheme.getColor(tcTextDisabled)
  fillRect(rect(sendBtnBounds.x, sendBtnBounds.y, sendBtnBounds.w, 1), sendBtnBorderC)
  fillRect(rect(sendBtnBounds.x, sendBtnBounds.y + sendBtnBounds.h - 1, sendBtnBounds.w, 1), sendBtnBorderC)
  fillRect(rect(sendBtnBounds.x, sendBtnBounds.y, 1, sendBtnBounds.h), sendBtnBorderC)
  fillRect(rect(sendBtnBounds.x + sendBtnBounds.w - 1, sendBtnBounds.y, 1, sendBtnBounds.h), sendBtnBorderC)
  # Icon: stop when streaming, send when idle
  if panel.isStreaming:
    drawIconCentered(iiStop, sendBtnBounds)
  else:
    drawIconCentered(iiSend, sendBtnBounds)

  # Resize handle at left edge
  let handleX = bounds.x + 2
  let midY = bounds.y + bounds.h div 2
  for i in 0..2:
    fillRect(rect(handleX, midY - 8 + i * 6, 2, 2), borderC)

  # Left border (drawn last so it shows through the header)
  fillRect(rect(bounds.x, bounds.y, 1, bounds.h), borderC)
