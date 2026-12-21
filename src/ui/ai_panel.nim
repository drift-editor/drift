## AI Chat Panel
## Right-side panel for AI conversations

import std/strutils
import uirelays
import uirelays/screen
import uirelays/input
import theme, icons
import ../utils/md_segments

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
  ModelButtonWidth = 112
  VariantsButtonWidth = 58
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
  ChatMessage* = object
    role*: string
    content*: string
    thinking*: string   ## Reasoning/thinking content, shown separately (muted)
    segments*: seq[MdSegment]  ## Cached parsed markdown segments for assistant messages.

  MdChunk = object
    kind: MdSegmentKind
    text: string
    url: string

  MdLine = object
    chunks: seq[MdChunk]
    level: int
    prefix: string
    indent: int
    codeBg: bool
    leftBar: bool
    isRule: bool

  BubbleLayout = object
    x, y, w, h: int
    textColor: Color
    bgColor: Color
    accentBar: bool
    lines: seq[MdLine]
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
    onStop*: proc()
    onAgentMenu*: proc(x, y: int)
    onModelMenu*: proc(x, y: int)
    onPlanModeToggle*: proc()
    onVariantsMenu*: proc(x, y: int)
    hoverAgentMenu*: bool
    hoverSendButton*: bool
    hoverModelMenu*: bool
    hoverPlanMode*: bool
    hoverVariants*: bool
    hoverInput*: bool
    placeholder*: string
    subtitle*: string
    modelPreset*: string
    showModelControls*: bool
    showVariants*: bool          ## Show the reasoning-effort variants button (thinking-capable provider only).
    reasoningEffort*: string     ## Current effort label shown on the variants button ("high"/"max").
    planMode*: bool
    userScrolledUp*: bool
    rightClickedMessageIndex*: int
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
    onStop: nil,
    onAgentMenu: nil,
    onModelMenu: nil,
    onPlanModeToggle: nil,
    hoverAgentMenu: false,
    hoverSendButton: false,
    hoverModelMenu: false,
    hoverPlanMode: false,
    hoverVariants: false,
    hoverInput: false,
    placeholder: placeholder,
    subtitle: "",
    modelPreset: "lightweight",
    showModelControls: false,
    showVariants: false,
    reasoningEffort: "high",
    userScrolledUp: false,
    rightClickedMessageIndex: -1,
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
  var pos = paraStart
  while pos < paraEnd:
    if text[pos] == ' ':
      while pos < paraEnd and text[pos] == ' ':
        inc pos
      lineEnd = pos
      continue
    let wordStart = pos
    while pos < paraEnd and text[pos] != ' ':
      inc pos
    let wordEnd = pos

    if lineEnd > lineStart and
       font.measureText(text[lineStart ..< wordEnd]).w > maxW:
      var trimEnd = lineEnd
      while trimEnd > lineStart and text[trimEnd - 1] == ' ':
        dec trimEnd
      if trimEnd > lineStart:
        lines.add(VisualLine(text: text[lineStart ..< trimEnd],
                             startByte: lineStart, endByte: trimEnd))
        lineStart = wordStart
        lineEnd = wordStart
        pos = wordStart
        continue
      lineStart = wordStart
      lineEnd = wordStart

    if font.measureText(text[wordStart ..< wordEnd]).w > maxW:
      # A single word wider than the field: hard-break on rune boundaries.
      var chunkStart = wordStart
      var chunkEnd = wordStart
      while chunkEnd < wordEnd:
        let nb = nextRuneBoundary(text, chunkEnd)
        if chunkEnd > chunkStart and
           font.measureText(text[chunkStart ..< nb]).w > maxW:
          lines.add(VisualLine(text: text[chunkStart ..< chunkEnd],
                               startByte: chunkStart, endByte: chunkEnd))
          chunkStart = chunkEnd
        else:
          chunkEnd = nb
      lineStart = chunkStart
      lineEnd = chunkEnd
    else:
      lineEnd = wordEnd

  if lineEnd > lineStart:
    var trimEnd = lineEnd
    while trimEnd > lineStart and text[trimEnd - 1] == ' ':
      dec trimEnd
    if trimEnd > lineStart:
      lines.add(VisualLine(text: text[lineStart ..< trimEnd],
                           startByte: lineStart, endByte: trimEnd))
    else:
      lines.add(VisualLine(text: "", startByte: lineStart, endByte: lineStart))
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

proc inputAreaBounds*(panel: AIPanel, bounds: Rect): Rect =
  rect(bounds.x, bounds.y + bounds.h - panel.composerHeight,
       bounds.w, panel.composerHeight)

proc inputFieldBounds*(panel: AIPanel, bounds: Rect): Rect =
  let area = panel.inputAreaBounds(bounds)
  rect(area.x + MessagePadding, area.y + ToolbarHeight + 6,
       max(0, bounds.w - MessagePadding * 2),
       max(0, area.h - ToolbarHeight - 12))

proc messagesAreaBounds*(panel: AIPanel, bounds: Rect): Rect =
  rect(bounds.x, bounds.y + HeaderHeight, bounds.w,
       max(0, bounds.h - HeaderHeight - panel.composerHeight))

proc sendButtonBounds(field: Rect): Rect =
  rect(field.x + field.w - SendButtonSize - SendButtonInset,
       field.y + field.h - SendButtonSize - SendButtonInset,
       SendButtonSize, SendButtonSize)

proc composerTextWidth(field: Rect): int =
  max(0, field.w - InputPaddingX * 2 - InputRightGutter)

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
  let needed = InputChrome + max(MinInnerHeight, lineCount * lineH)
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

proc bubbleTextColorFor(bg: Color): Color =
  ## Choose white or near-black text depending on background luminance.
  ## Note: user bubbles now use the primary text color directly, so this helper
  ## is only relevant for the legacy accent background path if it is re-enabled.
  let r = bg.r.float
  let g = bg.g.float
  let b = bg.b.float
  let luminance = 0.299 * r + 0.587 * g + 0.114 * b
  if luminance > 140:
    color(0, 0, 0, 255)
  else:
    color(255, 255, 255, 255)

proc wrapTextToWidth(text: string, font: Font, maxW: int): seq[string] =
  if maxW <= 0:
    # Can't wrap at all — return full text so nothing is lost; the caller
    # should clip at the rendering stage to prevent visual overflow.
    return @[text]
  if text.len == 0:
    # Preserve a single empty line so code-blocks with blank lines keep
    # the correct vertical spacing in the bubble layout.
    return @[""]
  var lines: seq[string]
  for rawLine in text.split('\n'):
    var currentLine = ""
    for word in rawLine.split(' '):
      # If a single word is wider than maxW, hard-break it by character so long
      # URLs/identifiers don't overflow the bubble.
      var w = word
      while font.measureText(w).w > maxW and w.len > 1:
        # Find the longest prefix of w that fits.
        var cut = w.len
        while cut > 1 and font.measureText(w[0..<cut]).w > maxW:
          dec cut
        if cut < 1: cut = 1
        let chunk = w[0..<cut]
        if currentLine.len > 0:
          lines.add(currentLine)
          currentLine = ""
        lines.add(chunk)
        w = w[cut..^1]
      let test = if currentLine.len > 0: currentLine & " " & w else: w
      if font.measureText(test).w > maxW and currentLine.len > 0:
        lines.add(currentLine)
        currentLine = w
      else:
        currentLine = test
    if currentLine.len > 0:
      lines.add(currentLine)
    elif rawLine.len == 0:
      lines.add("")
  result = lines

proc wrapMdSegments(segments: seq[MdSegment], font: Font, maxW: int): seq[MdLine] =
  ## Flatten markdown segments into visual lines that fit inside maxW.
  ## Block-level elements (headings, code blocks, lists, quotes) get their own
  ## styled line(s); inline elements are accumulated and wrapped together.
  if maxW <= 0:
    return @[]

  var lines: seq[MdLine]
  var currentLine = MdLine()
  var currentLineText = ""

  proc flushLine() =
    if currentLine.chunks.len > 0 or currentLine.isRule:
      lines.add(currentLine)
    currentLine = MdLine()
    currentLineText = ""

  proc appendInlineChunk(kind: MdSegmentKind; text, url: string) =
    var remaining = text
    while remaining.len > 0:
      let candidate = currentLineText & remaining
      let candidateW = font.measureText(candidate).w
      if candidateW <= maxW or currentLineText.len == 0:
        currentLine.chunks.add(MdChunk(kind: kind, text: remaining, url: url))
        currentLineText = candidate
        remaining = ""
      else:
        if currentLineText.len > 0:
          flushLine()
        else:
          # Single segment is too wide; hard-break it by character.
          var cut = remaining.len
          while cut > 1 and font.measureText(remaining[0..<cut]).w > maxW:
            dec cut
          if cut < 1: cut = 1
          currentLine.chunks.add(MdChunk(kind: kind, text: remaining[0..<cut], url: url))
          currentLineText = remaining[0..<cut]
          flushLine()
          remaining = remaining[cut..^1]

  for s in segments:
    case s.kind
    of mskBreak:
      flushLine()
    of mskRule:
      flushLine()
      lines.add(MdLine(isRule: true))
    of mskHeading:
      flushLine()
      for line in wrapTextToWidth(s.text, font, maxW):
        var l = MdLine(level: s.level)
        l.chunks.add(MdChunk(kind: mskHeading, text: line))
        lines.add(l)
    of mskCodeBlock:
      flushLine()
      for line in wrapTextToWidth(s.text, font, maxW):
        var l = MdLine(codeBg: true)
        l.chunks.add(MdChunk(kind: mskCodeBlock, text: line))
        lines.add(l)
    of mskBlockquote:
      flushLine()
      let indent = max(0, s.level) * 12
      for line in wrapTextToWidth(s.text, font, max(8, maxW - indent)):
        var l = MdLine(leftBar: true, indent: indent)
        l.chunks.add(MdChunk(kind: mskBlockquote, text: line))
        lines.add(l)
    of mskListItem:
      flushLine()
      let indent = max(0, s.level) * 12
      for line in wrapTextToWidth(s.text, font, max(8, maxW - indent)):
        var l = MdLine(indent: indent)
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

    # Send/Stop button: inside input box, bottom-right overflow
    let sendBtnBounds = sendButtonBounds(field)
    if e.button == LeftButton and sendBtnBounds.contains(point(e.x, e.y)):
      if panel.isStreaming:
        if panel.onStop != nil:
          panel.onStop()
      else:
        panel.sendCurrentMessage()
      return true

    # Agent menu button: switch provider/agent and start a fresh session
    let iconBtnSize = 28
    let iconBtnX = bounds.x + bounds.w - iconBtnSize - 8
    let iconBtnY = bounds.y + (HeaderHeight - iconBtnSize) div 2
    let iconBtnBounds = rect(iconBtnX, iconBtnY, iconBtnSize, iconBtnSize)
    if e.button == LeftButton and iconBtnBounds.contains(point(e.x, e.y)):
      if panel.onAgentMenu != nil:
        panel.onAgentMenu(e.x, e.y)
      return true

    # Model selection dropdown above input box (unified preset/model picker)
    if panel.showModelControls:
      let toolbarY = area.y + 4
      let modelBtnBounds = rect(bounds.x + MessagePadding, toolbarY, ModelButtonWidth, ToolbarHeight - 2)
      if e.button == LeftButton and modelBtnBounds.contains(point(e.x, e.y)):
        if panel.onModelMenu != nil:
          panel.onModelMenu(e.x, e.y)
        return true

      # Plan/Build toggle (next to model selector)
      let toggleW = 72
      let toggleH = ToolbarHeight - 2
      let toggleX = modelBtnBounds.x + modelBtnBounds.w + 8
      if e.button == LeftButton and rect(toggleX, toolbarY, toggleW, toggleH).contains(point(e.x, e.y)):
        if panel.onPlanModeToggle != nil:
          panel.onPlanModeToggle()
        return true

      # Variants (reasoning-effort) menu, after the Plan/Build toggle
      if panel.showVariants and e.button == LeftButton:
        let varX = toggleX + toggleW + 8
        if rect(varX, toolbarY, VariantsButtonWidth, toggleH).contains(point(e.x, e.y)):
          if panel.onVariantsMenu != nil:
            panel.onVariantsMenu(e.x, e.y)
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

    let inputContentTop = if panel.showModelControls: area.y + ToolbarHeight else: area.y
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
    let area = panel.inputAreaBounds(bounds)
    let iconBtnSize = 28
    let iconBtnX = bounds.x + bounds.w - iconBtnSize - 8
    let iconBtnY = bounds.y + (HeaderHeight - iconBtnSize) div 2
    panel.hoverAgentMenu = rect(iconBtnX, iconBtnY, iconBtnSize, iconBtnSize).contains(point(e.x, e.y))
    panel.hoverModelMenu = false
    panel.hoverVariants = false
    panel.hoverInput = false
    if panel.showModelControls:
      let toolbarY = area.y + 4
      let modelBtnBounds = rect(bounds.x + MessagePadding, toolbarY, ModelButtonWidth, ToolbarHeight - 2)
      panel.hoverModelMenu = modelBtnBounds.contains(point(e.x, e.y))
      # Plan/Build toggle hover
      let toggleW = 72
      let toggleH = ToolbarHeight - 2
      let toggleX = modelBtnBounds.x + modelBtnBounds.w + 8
      panel.hoverPlanMode = rect(toggleX, toolbarY, toggleW, toggleH).contains(point(e.x, e.y))
      # Variants button hover
      panel.hoverVariants = panel.showVariants and
        rect(toggleX + toggleW + 8, toolbarY, VariantsButtonWidth, toggleH).contains(point(e.x, e.y))
      # Input text area starts below the model toolbar
      panel.hoverInput = e.y >= area.y + ToolbarHeight
    else:
      panel.hoverInput = e.y >= area.y
    let field = panel.inputFieldBounds(bounds)
    panel.hoverSendButton = sendButtonBounds(field).contains(point(e.x, e.y))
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
    let newOffset = base + wheelDelta * 20
    panel.scrollOffset = int(clamp(newOffset, 0, int64(high(int))))
    # userScrolledUp is determined at render time after clamping to content height
    if panel.scrollOffset != oldOffset:
      return true
  false

proc computeBubbleLayouts(panel: AIPanel, font: Font, bounds: Rect): seq[BubbleLayout] =
  let maxW = bounds.w - MessagePadding * 4
  let fm = font.getFontMetrics()
  let textC = currentTheme.getColor(tcText)
  let bgColorAssistant = currentTheme.getColor(tcBackground)
  # Reuse cached layouts if messages, bounds, font, or theme haven't changed.
  if panel.cachedBubblesValid and
     panel.cachedBoundsW == bounds.w and
     panel.cachedLineHeight == fm.lineHeight and
     panel.cachedBgColor == bgColorAssistant:
    return panel.cachedBubbles
  var y = MessagePadding
  for i, msg in panel.messages:
    let isUser = msg.role == "user"
    let bgColor = if isUser: currentTheme.getColor(tcSurfaceHover) else: currentTheme.getColor(tcBackground)

    var lines: seq[MdLine]
    var totalH = 0
    # Thinking section (assistant only): shown as muted, prefixed with a label.
    var thinkingLines: seq[string]
    if not isUser and msg.thinking.len > 0:
      thinkingLines.add("💭 Thinking")
      totalH += fm.lineHeight
      for tl in wrapTextToWidth(msg.thinking, font, maxW):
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
          var line = MdLine()
          line.chunks.add(MdChunk(kind: mskText, text: wl))
          lines.add(line)
          totalH += fm.lineHeight
      elif msg.segments.len > 0:
        for line in wrapMdSegments(msg.segments, font, maxW):
          lines.add(line)
          totalH += fm.lineHeight
      else:
        for wl in wrapTextToWidth(msg.content, font, maxW):
          var line = MdLine()
          line.chunks.add(MdChunk(kind: mskText, text: wl))
          lines.add(line)
          totalH += fm.lineHeight
    elif isUser:
      # A user message always has content; guard against empty.
      discard
    else:
      # Assistant message with only thinking and no content yet: show a
      # placeholder so the bubble isn't zero-height while streaming.
      if thinkingLines.len > 0 and msg.content.len == 0 and panel.isStreaming:
        discard  # thinking already gives height
      else:
        var line = MdLine()
        line.chunks.add(MdChunk(kind: mskText, text: ""))
        lines.add(line)
        totalH += fm.lineHeight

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
      thinkingLines: thinkingLines,
      messageIndex: i
    ))
    y += bubbleH + MessageGap

  # Update cache
  panel.cachedBubbles = result
  panel.cachedBoundsW = bounds.w
  panel.cachedLineHeight = fm.lineHeight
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
  let iconBtnSize = 28
  let iconBtnX = bounds.x + bounds.w - iconBtnSize - 8
  let iconBtnY = bounds.y + (HeaderHeight - iconBtnSize) div 2
  let iconBtnBounds = rect(iconBtnX, iconBtnY, iconBtnSize, iconBtnSize)
  let headerTextY = bounds.y + (HeaderHeight - fm.lineHeight) div 2
  let titleFont = styledFont(font, {FontStyle.bold})
  let titleText = "AI Chat"
  let titleW = titleFont.measureText(titleText).w
  discard titleFont.drawText(bounds.x + 12, headerTextY, titleText, textC,
                             color(0, 0, 0, 0))
  if panel.subtitle.len > 0:
    let subtitleRight = iconBtnX - 8
    let subtitleMaxW = subtitleRight - (bounds.x + 12 + titleW + 16)
    if subtitleMaxW > 0:
      let subtitle = truncateToWidth(panel.subtitle, font, subtitleMaxW)
      if subtitle.len > 0:
        let subtitleW = font.measureText(subtitle).w
        discard font.drawText(subtitleRight - subtitleW, headerTextY,
                              subtitle, textMuted, color(0, 0, 0, 0))

  # Header buttons
  # Agent menu icon button (soft hover fill, consistent with other icon buttons)
  if panel.hoverAgentMenu:
    fillRect(iconBtnBounds, bgHover)
  drawIconCentered(iiAdd, iconBtnBounds)

  # Messages area
  let messagesBounds = panel.messagesAreaBounds(bounds)
  let messagesY = messagesBounds.y
  let messagesH = messagesBounds.h

  # Clip messages area
  setClipRect(messagesBounds)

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

      let isUser = panel.messages[bubble.messageIndex].role == "user"
      var lineY = drawY + MessagePadding
      # Thinking section: rendered first, in muted color.
      for line in bubble.thinkingLines:
        discard font.drawText(bubble.x + MessagePadding, lineY, line, textMuted, color(0, 0, 0, 0))
        lineY += fm.lineHeight
      for line in bubble.lines:
        let lineX = bubble.x + MessagePadding + line.indent
        if line.isRule:
          let ruleY = lineY + fm.lineHeight div 2
          fillRect(rect(lineX, ruleY, max(0, bubble.w - MessagePadding * 2 - line.indent), 1), borderC)
          lineY += fm.lineHeight
          continue
        if line.codeBg:
          let bgW = max(0, bubble.w - MessagePadding * 2 - line.indent)
          fillRect(rect(lineX, lineY, bgW, fm.lineHeight), bgHover)
        if line.leftBar:
          fillRect(rect(lineX, lineY, 3, fm.lineHeight), textMuted)
        var chunkX = lineX + (if line.leftBar: 8 else: 0)
        for chunk in line.chunks:
          let c = chunkColor(chunk.kind, isUser, bubble.textColor, textMuted, accentC)
          if chunk.kind == mskCode and not line.codeBg:
            let cw = font.measureText(chunk.text).w
            fillRect(rect(chunkX, lineY, cw, fm.lineHeight), bgHover)
          discard font.drawText(chunkX, lineY, chunk.text, c, color(0, 0, 0, 0))
          chunkX += font.measureText(chunk.text).w
        lineY += fm.lineHeight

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

  # Model selector dropdown above input box (built-in agent only)
  if panel.showModelControls:
    let toolbarY = inputY + 4
    let modelBtnBounds = rect(bounds.x + MessagePadding, toolbarY, ModelButtonWidth, ToolbarHeight - 2)
    let preset = panel.modelPreset.toLowerAscii()
    let modelLabel = case preset
      of "auto": "Auto"
      of "heavyweight": "Heavy"
      else: "Light"
    # Color-coded status dot identifies the active preset at a glance
    let dotColor = case preset
      of "auto": currentTheme.getColor(tcInfo)
      of "heavyweight": currentTheme.getColor(tcWarning)
      else: currentTheme.getColor(tcSuccess)

    # Background: subtle hover fill makes the control feel interactive
    let btnBg = if panel.hoverModelMenu: currentTheme.getColor(tcSurfaceHover) else: headerBg
    fillRect(modelBtnBounds, btnBg)
    # Border: accent on hover, normal border otherwise
    let modelBtnBorderC = if panel.hoverModelMenu: accentC else: borderC
    fillRect(rect(modelBtnBounds.x, modelBtnBounds.y, modelBtnBounds.w, 1), modelBtnBorderC)
    fillRect(rect(modelBtnBounds.x, modelBtnBounds.y + modelBtnBounds.h - 1, modelBtnBounds.w, 1), modelBtnBorderC)
    fillRect(rect(modelBtnBounds.x, modelBtnBounds.y, 1, modelBtnBounds.h), modelBtnBorderC)
    fillRect(rect(modelBtnBounds.x + modelBtnBounds.w - 1, modelBtnBounds.y, 1, modelBtnBounds.h), modelBtnBorderC)

    let textY = modelBtnBounds.y + (modelBtnBounds.h - fm.lineHeight) div 2

    # Status dot (left)
    let dotCx = modelBtnBounds.x + 12
    let dotCy = modelBtnBounds.y + modelBtnBounds.h div 2
    fillRect(rect(dotCx - 2, dotCy - 2, 4, 4), dotColor)

    # Label
    discard font.drawText(modelBtnBounds.x + 20, textY, modelLabel, textC, color(0, 0, 0, 0))

    # Vertical separator before the chevron (dropdown affordance)
    let sepX = modelBtnBounds.x + modelBtnBounds.w - 22
    fillRect(rect(sepX, modelBtnBounds.y + 4, 1, modelBtnBounds.h - 8), borderC)

    # Chevron-down icon (the dropdown arrow)
    drawIconCentered(iiChevronDown, rect(sepX + 2, modelBtnBounds.y, 18, modelBtnBounds.h))

    # Plan/Build toggle button (next to model selector)
    let toggleW = 72
    let toggleH = ToolbarHeight - 2
    let toggleX = modelBtnBounds.x + modelBtnBounds.w + 8
    let toggleBounds = rect(toggleX, toolbarY, toggleW, toggleH)
    let toggleBg = if panel.hoverPlanMode: currentTheme.getColor(tcSurfaceHover) else: headerBg
    fillRect(toggleBounds, toggleBg)
    # Active side highlight (neutral surface, not the blue accent)
    let halfW = toggleW div 2
    let activeBg = currentTheme.getColor(tcSurfaceHover)
    if panel.planMode:
      fillRect(rect(toggleBounds.x, toggleBounds.y, halfW, toggleBounds.h), activeBg)
    else:
      fillRect(rect(toggleBounds.x + halfW, toggleBounds.y, toggleW - halfW, toggleBounds.h), activeBg)
    # Border on top so the (hover) border spans the full toggle, not just one half
    let toggleBorderC = if panel.hoverPlanMode: accentC else: borderC
    fillRect(rect(toggleBounds.x, toggleBounds.y, toggleBounds.w, 1), toggleBorderC)
    fillRect(rect(toggleBounds.x, toggleBounds.y + toggleBounds.h - 1, toggleBounds.w, 1), toggleBorderC)
    fillRect(rect(toggleBounds.x, toggleBounds.y, 1, toggleBounds.h), toggleBorderC)
    fillRect(rect(toggleBounds.x + toggleBounds.w - 1, toggleBounds.y, 1, toggleBounds.h), toggleBorderC)
    # Labels with horizontal padding
    let pad = 4
    let labelY = toggleBounds.y + (toggleBounds.h - fm.lineHeight) div 2
    let planLabel = "Plan"
    let buildLabel = "Build"
    let planLabelW = font.measureText(planLabel).w
    let buildLabelW = font.measureText(buildLabel).w
    let activeLabel = currentTheme.getColor(tcText)
    let leftLabelColor = if panel.planMode: activeLabel else: textMuted
    let rightLabelColor = if panel.planMode: textMuted else: activeLabel
    discard font.drawText(toggleBounds.x + pad + (halfW - pad * 2 - planLabelW) div 2, labelY, planLabel, leftLabelColor, color(0, 0, 0, 0))
    discard font.drawText(toggleBounds.x + halfW + pad + (halfW - pad * 2 - buildLabelW) div 2, labelY, buildLabel, rightLabelColor, color(0, 0, 0, 0))

    # Variants (reasoning-effort) button, after the Plan/Build toggle. Shown only
    # for thinking-capable providers; opens a menu to pick the effort variant.
    if panel.showVariants:
      let varX = toggleBounds.x + toggleW + 8
      let varBounds = rect(varX, toolbarY, VariantsButtonWidth, toggleH)
      let varBg = if panel.hoverVariants: currentTheme.getColor(tcSurfaceHover) else: headerBg
      fillRect(varBounds, varBg)
      let varBorderC = if panel.hoverVariants: accentC else: borderC
      fillRect(rect(varBounds.x, varBounds.y, varBounds.w, 1), varBorderC)
      fillRect(rect(varBounds.x, varBounds.y + varBounds.h - 1, varBounds.w, 1), varBorderC)
      fillRect(rect(varBounds.x, varBounds.y, 1, varBounds.h), varBorderC)
      fillRect(rect(varBounds.x + varBounds.w - 1, varBounds.y, 1, varBounds.h), varBorderC)
      let effLabel = capitalizeAscii(if panel.reasoningEffort.len > 0: panel.reasoningEffort else: "high")
      # Brain glyph prefix hints this is the thinking control.
      let varText = "◇ " & effLabel
      let varTextW = font.measureText(varText).w
      discard font.drawText(varBounds.x + (VariantsButtonWidth - varTextW) div 2, labelY, varText, textMuted, color(0, 0, 0, 0))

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

  # Cursor blink
  var blink = false
  if panel.focused:
    let ticks = getTicks()
    if ticks - panel.lastBlinkTick > 500:
      panel.cursorVisible = not panel.cursorVisible
      panel.lastBlinkTick = ticks
    blink = panel.cursorVisible

  if panel.focused and blink:
    let (cursorLine, cursorX) = caretVisualPos(panel.inputLayout, panel.cursorPos, font)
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
