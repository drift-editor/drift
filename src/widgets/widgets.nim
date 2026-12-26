## Reusable UI Widget Components

import uirelays
import uirelays/[coords, screen]
import ../ui/theme, ../ui/icons

type
  InputBox* = object
    text*: string
    placeholder*: string
    icon*: IconId
    focused*: bool
    showClear*: bool
    cursorPos*: int = 0

  InputBoxState* = object
    text*: string
    placeholder*: string
    icon*: IconId
    focused*: bool
    showClear*: bool
    hovered*: bool

  Toggle* = object
    active*: bool
    hovered*: bool
    icon*: IconId = iiNone

  IconButton* = object
    icon*: IconId
    hovered*: bool

  ActionButton* = object
    text*: string
    hovered*: bool

const
  WidgetPadding* = 4
  InputHeight* = 26
  ToggleSize* = 20

proc newInputBox*(text = "", placeholder = "", icon = iiSearch, cursorPos = 0): InputBox =
  InputBox(text: text, placeholder: placeholder, icon: icon, cursorPos: cursorPos)

proc inputClearRect*(bounds: Rect; rightInset = 0): Rect =
  rect(bounds.x + bounds.w - rightInset - 24, bounds.y + (bounds.h - 20) div 2, 20, 20)

proc nextRunePos(s: string; pos: int): int =
  result = clamp(pos, 0, s.len)
  if result < s.len:
    inc result
    while result < s.len and (ord(s[result]) and 0xC0) == 0x80:
      inc result

proc fitTextToWidth*(font: Font; text: string; maxW: int): string =
  ## Largest rune-aligned prefix of `text` that fits `maxW` (binary search on widths).
  if text.len == 0 or maxW <= 0: return ""
  if measureText(font, text).w <= maxW: return text
  var ends: seq[int] = @[]
  var i = 0
  while i < text.len:
    i = nextRunePos(text, i)
    ends.add(i)
  var lo = 0
  var hi = ends.len - 1
  var bestEnd = 0
  while lo <= hi:
    let mid = (lo + hi) div 2
    let endPos = ends[mid]
    if measureText(font, text[0 ..< endPos]).w <= maxW:
      bestEnd = endPos
      lo = mid + 1
    else:
      hi = mid - 1
  if bestEnd > 0: result = text[0 ..< bestEnd] else: result = ""

proc inputTextMetrics(box: InputBox; font: Font; bounds: Rect; rightInset: int): tuple[textX, textW, firstChar: int] =
  result.textX = if box.icon != iiNone: bounds.x + 26 else: bounds.x + 8
  let rightEdge = if box.showClear and box.text.len > 0:
    inputClearRect(bounds, rightInset).x - 4
  else:
    bounds.x + bounds.w - rightInset - 6
  result.textW = max(0, rightEdge - result.textX)
  result.firstChar = 0
  let cpos = clamp(box.cursorPos, 0, box.text.len)
  if box.focused and measureText(font, box.text[0 ..< cpos]).w > result.textW - 4:
    while result.firstChar < cpos and
        measureText(font, box.text[result.firstChar ..< cpos]).w > result.textW - 4:
      result.firstChar = nextRunePos(box.text, result.firstChar)
      if result.firstChar > cpos: result.firstChar = cpos

proc render*(box: InputBox; font: Font; bounds: Rect; hovered, blink: bool; cursorPosOverride: int = -1; accent, bg, borderC, textC, placeholderC: Color; rightInset: int = 0) =
  let inputBg = bg
  fillRect(bounds, inputBg)
  drawFrame(bounds, if box.focused: accent else: borderC)

  if box.icon != iiNone:
    drawIcon(box.icon, bounds.x + 6, bounds.y + (bounds.h - 16) div 2)

  let m = inputTextMetrics(box, font, bounds, rightInset)
  let display = if box.text.len > 0: box.text[m.firstChar .. ^1] else: box.placeholder
  let textColor = if box.text.len > 0: textC else: placeholderC
  let textClip = fitTextToWidth(font, display, m.textW)
  let textH = measureText(font, "M").h
  let textY = bounds.y + (bounds.h - textH) div 2
  discard drawText(font, m.textX, textY, textClip, textColor, color(0, 0, 0, 0))

  if box.focused and blink:
    let cpos = clamp(cursorPosOverride, 0, box.text.len)
    let beforeCursor = box.text[m.firstChar ..< max(m.firstChar, cpos)]
    let cursorX = m.textX + measureText(font, beforeCursor).w
    let cursorH = textH + 2
    fillRect(rect(min(cursorX, m.textX + m.textW - 2), bounds.y + (bounds.h - cursorH) div 2, 2, cursorH), accent)

  if box.showClear and box.text.len > 0:
    let clearBounds = inputClearRect(bounds, rightInset)
    if hovered:
      fillRect(clearBounds, currentTheme.getColor(tcSurfaceHover))
    drawIconCentered(iiClose, clearBounds)

proc inputCursorIndexAt*(box: InputBox; font: Font; bounds: Rect; clickX: int; rightInset: int = 0): int =
  let m = inputTextMetrics(box, font, bounds, rightInset)
  result = box.text.len
  var i = m.firstChar
  while i < box.text.len:
    let nextPos = nextRunePos(box.text, i)
    if measureText(font, box.text[m.firstChar ..< nextPos]).w > clickX - m.textX:
      result = i
      return
    i = nextPos

proc handleMouse*(box: var InputBoxState; e: Event; bounds: Rect; editableWidth: int): bool =
  if e.kind == MouseDownEvent or e.kind == MouseMoveEvent:
    box.hovered = bounds.contains(point(e.x, e.y))
  if e.kind == MouseDownEvent and box.hovered:
    let textX = if box.icon != iiNone: bounds.x + 26 else: bounds.x + 8
    if box.showClear and box.text.len > 0 and inputClearRect(bounds).contains(point(e.x, e.y)):
      box.text.setLen(0)
      return true
    if e.x >= textX and e.x < textX + editableWidth:
      return true
  false

proc newToggle*(active = false): Toggle =
  Toggle(active: active)

proc render*(toggle: Toggle; font: Font; bounds: Rect; text: string; hovered: bool; accent, bg, bgHover, textC: Color) =
  let fg = if toggle.active: color(255, 255, 255, 255)
           elif hovered: textC
           else: currentTheme.getColor(tcTextSecondary)
  if toggle.active:
    fillRect(bounds, selectedRowBackground(accent))
  elif hovered:
    fillRect(bounds, bgHover)
  if toggle.icon != iiNone:
    drawIconCentered(toggle.icon, bounds)
  elif text.len > 0:
    let ext = measureText(font, text)
    discard drawText(font, bounds.x + (bounds.w - ext.w) div 2, bounds.y + (bounds.h - ext.h) div 2,
                     text, fg, color(0, 0, 0, 0))

proc handleMouse*(toggle: var Toggle; e: Event; bounds: Rect): bool =
  if e.kind == MouseDownEvent and bounds.contains(point(e.x, e.y)):
    toggle.active = not toggle.active
    return true
  if e.kind == MouseMoveEvent:
    toggle.hovered = bounds.contains(point(e.x, e.y))
  false

proc newIconButton*(icon: IconId): IconButton =
  IconButton(icon: icon)

proc render*(btn: IconButton; bounds: Rect; hovered: bool; bgHover: Color) =
  if hovered:
    fillRect(bounds, bgHover)
  drawIconCentered(btn.icon, bounds)

proc handleMouse*(btn: var IconButton; e: Event; bounds: Rect): bool =
  if e.kind == MouseDownEvent or e.kind == MouseMoveEvent:
    btn.hovered = bounds.contains(point(e.x, e.y))
  false

proc newActionButton*(text: string): ActionButton =
  ActionButton(text: text)

proc actionButtonWidth*(font: Font; text: string): int =
  measureText(font, text).w + 16

proc render*(btn: ActionButton; font: Font; bounds: Rect; hovered: bool; bg, bgHover, textC: Color) =
  let borderC = currentTheme.getColor(tcBorder)
  let buttonBg = if hovered: bgHover else: currentTheme.getColor(tcBackground)
  fillRect(bounds, buttonBg)
  drawFrame(bounds, borderC)
  let ext = measureText(font, btn.text)
  let tx = bounds.x + (bounds.w - ext.w) div 2
  let ty = bounds.y + (bounds.h - ext.h) div 2
  discard drawText(font, tx, ty, btn.text, textC, color(0, 0, 0, 0))

proc handleMouse*(btn: var ActionButton; e: Event; bounds: Rect): bool =
  if e.kind == MouseDownEvent and bounds.contains(point(e.x, e.y)):
    return true
  if e.kind == MouseMoveEvent:
    btn.hovered = bounds.contains(point(e.x, e.y))
  false
