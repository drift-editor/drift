## Debug panel — displays DAP debugging state, call stack, variables, and output.

import std/[os, strutils, unicode]
import uirelays
import uirelays/screen
import uirelays/input
import theme
import ../core/debug_types

const
  DbgSectionHeight* = 24
  DbgStatusHeight = 24
  DbgRowHeight* = 22
  DbgInputHeight* = 24
  DbgOutputHeight* = 96
  DbgStackMaxHeight* = 120
  DbgIndentWidth* = 16
  DbgVarMaxHeight = 132
  DbgConsoleContentMax = 72
  DbgOutputLineEstimate = 16
  DbgTopPad = 4
  DbgBottomPad = 4
  DbgInputGap = 4
  DbgHorizontalPad = 8

type
  DebugTreeNode* = ref object
    name*: string
    value*: string
    typeName*: string
    variablesReference*: int
    parentReference*: int
    evaluateName*: string
    children*: seq[DebugTreeNode]
    expanded*: bool
    loading*: bool

  DebugPanel* = ref object
    state*: DebugSessionState
    frames*: seq[StackFrame]
    varNodes*: seq[DebugTreeNode]
    output*: seq[string]
    stackScrollOffset*: int
    varScrollOffset*: int
    hoverStackRow*: int
    hoverVarRow*: int
    selectedVarNode*: DebugTreeNode
    lastClickTime*: int
    lastClickRow*: int
    inputText*: string
    inputFocused*: bool
    inputCursorPos*: int
    onNavigate*: proc(path: string; line, col: int)
    onVariablesRequest*: proc(variablesReference: int)
    onEvaluate*: proc(expression: string)
    onEditVariableRequest*: proc(node: DebugTreeNode)
    onSetVariable*: proc(variablesReference: int; name: string; value: string)
    onInputFocus*: proc()

# Panel lifecycle

proc newDebugPanel*(): DebugPanel =
  DebugPanel(
    state: dssOff,
    frames: @[],
    varNodes: @[],
    output: @[],
    stackScrollOffset: 0,
    varScrollOffset: 0,
    hoverStackRow: -1,
    hoverVarRow: -1,
    selectedVarNode: nil,
    lastClickTime: 0,
    lastClickRow: -1,
    inputText: "",
    inputFocused: false,
    inputCursorPos: 0,
    onNavigate: nil,
    onVariablesRequest: nil,
    onEvaluate: nil,
    onEditVariableRequest: nil,
    onSetVariable: nil,
    onInputFocus: nil
  )

proc clear*(panel: DebugPanel) =
  panel.state = dssOff
  panel.frames = @[]
  panel.varNodes = @[]
  panel.output = @[]
  panel.stackScrollOffset = 0
  panel.varScrollOffset = 0
  panel.hoverStackRow = -1
  panel.hoverVarRow = -1
  panel.selectedVarNode = nil
  panel.lastClickTime = 0
  panel.lastClickRow = -1
  panel.inputText = ""
  panel.inputFocused = false
  panel.inputCursorPos = 0

proc inputPrevBoundary(s: string; bytePos: int): int =
  if bytePos <= 0: return 0
  var off = 0
  var prev = 0
  for r in s.toRunes():
    off += ($r).len
    if off >= bytePos:
      return prev
    prev = off
  return prev

proc inputNextBoundary(s: string; bytePos: int): int =
  if bytePos >= s.len: return s.len
  var off = 0
  for r in s.toRunes():
    off += ($r).len
    if off > bytePos:
      return off
  return s.len

proc addOutput*(panel: DebugPanel; text: string) =
  for line in text.splitLines():
    panel.output.add(line)
  if panel.output.len > 500:
    panel.output = panel.output[^500..^1]

proc submitInput*(panel: DebugPanel) =
  let expr = panel.inputText.strip()
  if expr.len == 0:
    return
  panel.addOutput("> " & expr)
  panel.inputText = ""
  panel.inputCursorPos = 0
  if panel.onEvaluate != nil:
    panel.onEvaluate(expr)

proc canEditVariable*(node: DebugTreeNode): bool =
  node != nil and node.parentReference > 0 and node.name.len > 0

proc startEditingVariable*(panel: DebugPanel; node: DebugTreeNode) =
  if not node.canEditVariable:
    return
  panel.selectedVarNode = node
  if panel.onEditVariableRequest != nil:
    panel.onEditVariableRequest(node)

proc handleKey*(panel: DebugPanel; e: Event): bool =
  if e.kind != KeyDownEvent:
    return false
  if not panel.inputFocused:
    if e.key == KeyEnter and panel.selectedVarNode != nil and canEditVariable(panel.selectedVarNode):
      panel.startEditingVariable(panel.selectedVarNode)
      return true
    return false

  case e.key
  of KeyEnter:
    panel.submitInput()
    return true
  of KeyEsc:
    panel.inputFocused = false
    return true
  of KeyBackspace:
    if panel.inputCursorPos > 0:
      let start = inputPrevBoundary(panel.inputText, panel.inputCursorPos)
      panel.inputText = panel.inputText[0..<start] & panel.inputText[panel.inputCursorPos..^1]
      panel.inputCursorPos = start
    return true
  of KeyDelete:
    if panel.inputCursorPos < panel.inputText.len:
      let endPos = inputNextBoundary(panel.inputText, panel.inputCursorPos)
      panel.inputText = panel.inputText[0..<panel.inputCursorPos] & panel.inputText[endPos..^1]
    return true
  of KeyLeft:
    if panel.inputCursorPos > 0:
      panel.inputCursorPos = inputPrevBoundary(panel.inputText, panel.inputCursorPos)
    return true
  of KeyRight:
    if panel.inputCursorPos < panel.inputText.len:
      panel.inputCursorPos = inputNextBoundary(panel.inputText, panel.inputCursorPos)
    return true
  of KeyHome:
    panel.inputCursorPos = 0
    return true
  of KeyEnd:
    panel.inputCursorPos = panel.inputText.len
    return true
  of KeyV:
    let pasteMod = when defined(macosx): GuiPressed else: CtrlPressed
    if pasteMod in e.mods:
      let text = getClipboardText()
      if text.len > 0:
        var clean = text
        while clean.len > 0 and clean[^1] == '\0':
          clean.setLen(clean.len - 1)
        if clean.len > 0:
          if panel.inputCursorPos < panel.inputText.len:
            panel.inputText = panel.inputText[0..<panel.inputCursorPos] & clean & panel.inputText[panel.inputCursorPos..^1]
          else:
            panel.inputText.add(clean)
          panel.inputCursorPos += clean.len
          return true
  else:
    discard
  false

proc handleTextInput*(panel: DebugPanel; e: Event): bool =
  if not panel.inputFocused or e.kind != TextInputEvent:
    return false
  if e.text.len == 0:
    return false
  var text = ""
  for c in e.text:
    if c == '\0': break
    text.add(c)
  if text.len == 0 or text == "\b" or text == "\x7F":
    return false
  if panel.inputCursorPos < panel.inputText.len:
    panel.inputText = panel.inputText[0..<panel.inputCursorPos] & text & panel.inputText[panel.inputCursorPos..^1]
  else:
    panel.inputText.add(text)
  panel.inputCursorPos += text.len
  return true

proc clearVariables*(panel: DebugPanel) =
  panel.varNodes = @[]
  panel.varScrollOffset = 0
  panel.hoverVarRow = -1
  panel.selectedVarNode = nil

proc confirmSetVariable*(panel: DebugPanel; value: string) =
  ## Called by the app after the input dialog is confirmed; fires onSetVariable.
  if panel.selectedVarNode == nil or not panel.selectedVarNode.canEditVariable:
    return
  let node = panel.selectedVarNode
  if panel.onSetVariable != nil:
    panel.onSetVariable(node.parentReference, node.name, value)

proc addScopes*(panel: DebugPanel; scopes: seq[Scope]) =
  for s in scopes:
    panel.varNodes.add(DebugTreeNode(
      name: s.name,
      value: "",
      typeName: "",
      variablesReference: s.variablesReference,
      parentReference: 0,
      evaluateName: "",
      children: @[],
      expanded: false,
      loading: false
    ))

proc findNodeByRef*(panel: DebugPanel; variablesReference: int): DebugTreeNode =
  var stack = panel.varNodes
  while stack.len > 0:
    let node = stack.pop()
    if node.variablesReference == variablesReference:
      return node
    for child in node.children:
      stack.add(child)
  nil

proc addVariables*(panel: DebugPanel; variablesReference: int; variables: seq[DebugVariable]) =
  let parent = panel.findNodeByRef(variablesReference)
  if parent == nil:
    return
  parent.children = @[]
  for v in variables:
    parent.children.add(DebugTreeNode(
      name: v.name,
      value: v.value,
      typeName: v.typeName,
      variablesReference: v.variablesReference,
      parentReference: variablesReference,
      evaluateName: v.evaluateName,
      children: @[],
      expanded: false,
      loading: false
    ))
  parent.loading = false

# Tree flattening for rendering

type
  FlatVarRow = tuple[node: DebugTreeNode; depth: int]

proc flattenVariables(panel: DebugPanel): seq[FlatVarRow] =
  result = @[]
  var stack: seq[tuple[node: DebugTreeNode; depth: int]] = @[]
  # Add roots in reverse so they render left-to-right when popped
  for i in countdown(panel.varNodes.len - 1, 0):
    stack.add((panel.varNodes[i], 0))
  while stack.len > 0:
    let (node, depth) = stack.pop()
    result.add((node, depth))
    if node.expanded:
      # Add children in reverse so they render in order
      for i in countdown(node.children.len - 1, 0):
        stack.add((node.children[i], depth + 1))

proc canExpand(node: DebugTreeNode): bool =
  node.variablesReference > 0

proc displayLabel(node: DebugTreeNode): string =
  if node.value.len > 0:
    result = node.name & ": " & node.value
  else:
    result = node.name
  if node.typeName.len > 0:
    result.add("  (" & node.typeName & ")")

# Layout

type
  DebugPanelLayout* = object
    statusRect*: Rect
    stackHeaderRect*: Rect
    stackContentRect*: Rect
    varHeaderRect*: Rect
    varContentRect*: Rect
    consoleHeaderRect*: Rect
    consoleContentRect*: Rect
    inputDividerY*: int
    inputFieldRect*: Rect

proc computeDebugPanelLayout*(bounds: Rect; frameCount, varCount,
                              outputCount: int): DebugPanelLayout =
  ## Fit every section into the available bottom-panel height. When space is
  ## tight, the console and input stay usable and the stack/variables headers
  ## are dropped instead of drawing sections on top of each other.
  let x = bounds.x
  let w = max(0, bounds.w)
  let h = max(0, bounds.h)
  let top = bounds.y
  let inputBlockH = 1 + DbgInputGap + DbgInputHeight + DbgBottomPad
  let statusTotalH = DbgTopPad + DbgStatusHeight

  if h >= DbgBottomPad + DbgInputHeight:
    let fieldY = top + h - DbgBottomPad - DbgInputHeight
    result.inputFieldRect = rect(x + DbgHorizontalPad, fieldY,
                                 max(0, w - DbgHorizontalPad * 2),
                                 DbgInputHeight)
    result.inputDividerY = fieldY - DbgInputGap - 1

  if h >= statusTotalH:
    result.statusRect = rect(x, top + DbgTopPad, w, DbgStatusHeight)

  let dividerY = top + statusTotalH
  let headerTop = dividerY + 1
  let fullFixed = statusTotalH + 1 + DbgSectionHeight * 3 + inputBlockH
  let consoleFixed = statusTotalH + 1 + DbgSectionHeight + inputBlockH

  if h >= fullFixed:
    let contentBudget = h - fullFixed
    let desiredStack = min(max(0, frameCount) * DbgRowHeight, DbgStackMaxHeight)
    let desiredVars = min(max(0, varCount) * DbgRowHeight, DbgVarMaxHeight)
    let desiredConsole = min(max(0, outputCount) * DbgOutputLineEstimate,
                             DbgConsoleContentMax)
    let desiredTotal = desiredStack + desiredVars + desiredConsole

    var stackH, varsH, consoleH: int
    if contentBudget <= 0:
      discard
    elif desiredTotal == 0:
      consoleH = contentBudget
    elif desiredTotal <= contentBudget:
      stackH = desiredStack
      varsH = desiredVars
      consoleH = contentBudget - stackH - varsH
    else:
      stackH = contentBudget * desiredStack div desiredTotal
      varsH = contentBudget * desiredVars div desiredTotal
      consoleH = contentBudget - stackH - varsH

    result.stackHeaderRect = rect(x, headerTop, w, DbgSectionHeight)
    let stackContentY = headerTop + DbgSectionHeight
    result.stackContentRect = rect(x, stackContentY, w, stackH)

    let varsHeaderY = stackContentY + stackH
    result.varHeaderRect = rect(x, varsHeaderY, w, DbgSectionHeight)
    let varsContentY = varsHeaderY + DbgSectionHeight
    result.varContentRect = rect(x, varsContentY, w, varsH)

    let consoleHeaderY = varsContentY + varsH
    result.consoleHeaderRect = rect(x, consoleHeaderY, w, DbgSectionHeight)
    result.consoleContentRect = rect(x, consoleHeaderY + DbgSectionHeight,
                                     w, consoleH)
  elif h >= consoleFixed:
    result.consoleHeaderRect = rect(x, headerTop, w, DbgSectionHeight)
    let contentY = headerTop + DbgSectionHeight
    let contentBottom = top + h - inputBlockH
    result.consoleContentRect = rect(x, contentY, w,
                                     max(0, contentBottom - contentY))

proc centeredTextY(r: Rect; textH: int): int =
  r.y + max(0, (r.h - textH) div 2)

proc drawSectionHeader(label: string; r: Rect; font: Font; color: Color) =
  if r.h <= 0:
    return
  let fm = font.getFontMetrics()
  discard drawText(font, r.x + DbgHorizontalPad,
                   centeredTextY(r, fm.lineHeight), label, color,
                   color(0, 0, 0, 0))

# Render

proc render*(panel: DebugPanel; bounds: Rect; font: Font; uiFont: Font) =
  let bg        = currentTheme.getColor(tcSurface)
  let bgHover   = currentTheme.getColor(tcSurfaceHover)
  let borderC   = currentTheme.getColor(tcBorder)
  let textC     = currentTheme.getColor(tcText)
  let textMuted = currentTheme.getColor(tcTextSecondary)
  let successC  = currentTheme.getColor(tcSuccess)
  let errorC    = currentTheme.getColor(tcError)
  let accentC   = currentTheme.getColor(tcAccent)

  fillRect(bounds, bg)
  if bounds.w > 0 and bounds.h > 0:
    fillRect(rect(bounds.x + bounds.w - 1, bounds.y, 1, bounds.h), borderC)

  let fm = uiFont.getFontMetrics()
  let uiLineH = max(1, fm.lineHeight)
  let lineH = max(1, font.getFontMetrics().lineHeight)
  let flatVars = panel.flattenVariables()
  let layout = computeDebugPanelLayout(bounds, panel.frames.len,
                                       flatVars.len, panel.output.len)

  # Status line
  if layout.statusRect.h > 0:
    let statusY = centeredTextY(layout.statusRect, uiLineH)
    let statusLabel = "Status: "
    discard drawText(uiFont, bounds.x + DbgHorizontalPad, statusY, statusLabel,
                     textMuted, color(0, 0, 0, 0))
    let statusX = bounds.x + DbgHorizontalPad + measureText(uiFont, statusLabel).w + 4
    let statusColor = case panel.state
      of dssRunning: successC
      of dssStopped, dssError, dssTerminated: errorC
      else: textMuted
    discard drawText(uiFont, statusX, statusY, panel.state.statusString(),
                     statusColor, color(0, 0, 0, 0))

  let statusDividerY = bounds.y + DbgTopPad + DbgStatusHeight
  if layout.statusRect.h > 0 and
     (layout.stackHeaderRect.h > 0 or layout.consoleHeaderRect.h > 0):
    fillRect(rect(bounds.x + 4, statusDividerY, max(0, bounds.w - 8), 1), borderC)

  # Call stack
  if layout.varHeaderRect.h > 0:
    fillRect(rect(bounds.x + 4, layout.varHeaderRect.y,
                  max(0, bounds.w - 8), 1), borderC)
  if layout.stackHeaderRect.h > 0:
    drawSectionHeader("CALL STACK", layout.stackHeaderRect, uiFont, textMuted)

  let stackRect = layout.stackContentRect
  if stackRect.h > 0:
    let stackContentH = panel.frames.len * DbgRowHeight
    panel.stackScrollOffset = clamp(panel.stackScrollOffset, 0,
                                    max(0, stackContentH - stackRect.h))
    saveState()
    setClipRect(stackRect)
    for i, frame in panel.frames:
      let rowY = stackRect.y - panel.stackScrollOffset + i * DbgRowHeight
      let rowBounds = rect(stackRect.x, rowY, stackRect.w, DbgRowHeight)
      if i == panel.hoverStackRow and rowY + DbgRowHeight > stackRect.y and
         rowY < stackRect.y + stackRect.h:
        fillRect(rowBounds, bgHover)

      let frameText = if frame.source.len > 0:
        frame.name & "  —  " & extractFilename(frame.source) & ":" & $(frame.line + 1)
      else:
        frame.name
      let maxW = max(0, stackRect.w - 24)
      var displayText = frameText
      while displayText.len > 3 and measureText(uiFont, displayText).w > maxW:
        displayText.setLen(displayText.len - 1)
      if displayText != frameText:
        displayText.add("...")

      discard drawText(uiFont, stackRect.x + 12,
                       centeredTextY(rowBounds, uiLineH), displayText, textC,
                       color(0, 0, 0, 0))
    restoreState()

  # Variables
  if layout.varHeaderRect.h > 0:
    if layout.consoleHeaderRect.h > 0:
      fillRect(rect(bounds.x + 4, layout.consoleHeaderRect.y,
                    max(0, bounds.w - 8), 1), borderC)
    drawSectionHeader("VARIABLES", layout.varHeaderRect, uiFont, textMuted)

  let varsRect = layout.varContentRect
  if varsRect.h > 0:
    let varsContentH = flatVars.len * DbgRowHeight
    panel.varScrollOffset = clamp(panel.varScrollOffset, 0,
                                  max(0, varsContentH - varsRect.h))
    saveState()
    setClipRect(varsRect)
    for i, (node, depth) in flatVars:
      let rowY = varsRect.y - panel.varScrollOffset + i * DbgRowHeight
      let rowBounds = rect(varsRect.x, rowY, varsRect.w, DbgRowHeight)
      if i == panel.hoverVarRow and rowY + DbgRowHeight > varsRect.y and
         rowY < varsRect.y + varsRect.h:
        fillRect(rowBounds, bgHover)

      let indentX = varsRect.x + 12 + depth * DbgIndentWidth
      let prefix = if node.canExpand:
        (if node.expanded: "- " else: "+ ")
      else:
        "  "
      let label = displayLabel(node)
      let maxW = max(0, varsRect.w - (indentX - varsRect.x) - 12)
      var displayText = prefix & label
      while displayText.len > 3 and measureText(uiFont, displayText).w > maxW:
        displayText.setLen(displayText.len - 1)
      if displayText != (prefix & label):
        displayText.add("...")

      let textColor = if node.canExpand: textC else: textMuted
      discard drawText(uiFont, indentX, centeredTextY(rowBounds, uiLineH),
                       displayText, textColor, color(0, 0, 0, 0))
    restoreState()

  # Debug console
  if layout.consoleHeaderRect.h > 0:
    drawSectionHeader("DEBUG CONSOLE", layout.consoleHeaderRect, uiFont, textMuted)

  let consoleRect = layout.consoleContentRect
  if consoleRect.h > 0:
    let lineSkip = max(1, fontLineSkip(font))
    let padTop = 2
    let usableH = max(0, consoleRect.h - padTop)
    let visibleLines = usableH div lineSkip
    let startIdx = max(0, panel.output.len - visibleLines)
    saveState()
    setClipRect(consoleRect)
    var outY = consoleRect.y + padTop
    for i in startIdx ..< panel.output.len:
      discard drawText(font, consoleRect.x + 12, outY, panel.output[i],
                       textC, color(0, 0, 0, 0))
      outY += lineSkip
    restoreState()

  # Input field, anchored at the bottom of the panel.
  let field = layout.inputFieldRect
  if field.h > 0:
    if layout.inputDividerY >= bounds.y:
      fillRect(rect(bounds.x + 4, layout.inputDividerY,
                    max(0, bounds.w - 8), 1), borderC)

    let fieldBg = if panel.inputFocused: bgHover else: bg
    let fieldBorder = if panel.inputFocused: accentC else: borderC
    fillRect(field, fieldBg)
    fillRect(rect(field.x, field.y, field.w, 1), fieldBorder)
    fillRect(rect(field.x, field.y + field.h - 1, field.w, 1), fieldBorder)
    fillRect(rect(field.x, field.y, 1, field.h), fieldBorder)
    fillRect(rect(field.x + field.w - 1, field.y, 1, field.h), fieldBorder)

    let textY = centeredTextY(field, lineH)
    let prompt = "> "
    let promptX = field.x + DbgHorizontalPad
    let promptColor = if panel.inputFocused: accentC else: textMuted
    discard drawText(font, promptX, textY, prompt, promptColor,
                     color(0, 0, 0, 0))
    let promptW = measureText(font, prompt).w
    let textX = promptX + promptW + 2
    let maxTextW = max(0, field.x + field.w - DbgHorizontalPad - textX)

    if maxTextW > 0 and field.h > 2:
      saveState()
      setClipRect(rect(textX, field.y + 1, maxTextW, field.h - 2))
      if panel.inputText.len > 0:
        discard drawText(font, textX, textY, panel.inputText, textC,
                         color(0, 0, 0, 0))
      elif not panel.inputFocused:
        discard drawText(font, textX, textY, "Evaluate expression", textMuted,
                         color(0, 0, 0, 0))
      if panel.inputFocused:
        let cursorPrefix = if panel.inputCursorPos < panel.inputText.len:
          panel.inputText[0..<panel.inputCursorPos]
        else:
          panel.inputText
        let cursorX = textX + measureText(font, cursorPrefix).w
        fillRect(rect(cursorX, textY, 1, lineH), textC)
      restoreState()

# Mouse handling

proc handleMouse*(panel: DebugPanel; e: Event; bounds: Rect): bool =
  if not bounds.contains(point(e.x, e.y)):
    if e.kind == MouseMoveEvent:
      panel.hoverStackRow = -1
      panel.hoverVarRow = -1
    return false

  let flatVars = panel.flattenVariables()
  let layout = computeDebugPanelLayout(bounds, panel.frames.len,
                                       flatVars.len, panel.output.len)
  let stackRect = layout.stackContentRect
  let varsRect = layout.varContentRect
  let field = layout.inputFieldRect

  if e.kind == MouseWheelEvent:
    if stackRect.h > 0 and e.y >= stackRect.y and e.y < stackRect.y + stackRect.h:
      let stackContentH = panel.frames.len * DbgRowHeight
      let maxScroll = max(0, stackContentH - stackRect.h)
      panel.stackScrollOffset = clamp(panel.stackScrollOffset - e.y * DbgRowHeight,
                                      0, maxScroll)
      return true
    if varsRect.h > 0 and e.y >= varsRect.y and e.y < varsRect.y + varsRect.h:
      let varsContentH = flatVars.len * DbgRowHeight
      let maxScroll = max(0, varsContentH - varsRect.h)
      panel.varScrollOffset = clamp(panel.varScrollOffset - e.y * DbgRowHeight,
                                    0, maxScroll)
      return true
    return true

  # Call stack rows
  if stackRect.h > 0 and e.y >= stackRect.y and e.y < stackRect.y + stackRect.h:
    panel.inputFocused = false
    let rowIdx = (e.y - stackRect.y + panel.stackScrollOffset) div DbgRowHeight
    case e.kind
    of MouseMoveEvent:
      if rowIdx >= 0 and rowIdx < panel.frames.len:
        panel.hoverStackRow = rowIdx
      else:
        panel.hoverStackRow = -1
      panel.hoverVarRow = -1
      return true
    of MouseDownEvent:
      if rowIdx >= 0 and rowIdx < panel.frames.len:
        let frame = panel.frames[rowIdx]
        if panel.onNavigate != nil and frame.source.len > 0:
          panel.onNavigate(frame.source, frame.line, frame.column)
      return true
    else:
      discard

  # Variable rows
  if varsRect.h > 0 and e.y >= varsRect.y and e.y < varsRect.y + varsRect.h:
    panel.inputFocused = false
    let rowIdx = (e.y - varsRect.y + panel.varScrollOffset) div DbgRowHeight
    case e.kind
    of MouseMoveEvent:
      if rowIdx >= 0 and rowIdx < flatVars.len:
        panel.hoverVarRow = rowIdx
      else:
        panel.hoverVarRow = -1
      panel.hoverStackRow = -1
      return true
    of MouseDownEvent:
      if rowIdx >= 0 and rowIdx < flatVars.len:
        let (node, _) = flatVars[rowIdx]
        panel.selectedVarNode = node
        let now = getTicks()
        let isDoubleClick = (now - panel.lastClickTime < 400) and (panel.lastClickRow == rowIdx)
        panel.lastClickTime = now
        panel.lastClickRow = rowIdx
        if isDoubleClick and node.canEditVariable:
          panel.startEditingVariable(node)
          return true
        if node.canExpand:
          if node.expanded:
            node.expanded = false
          else:
            node.expanded = true
            if node.children.len == 0 and not node.loading and panel.onVariablesRequest != nil:
              node.loading = true
              panel.onVariablesRequest(node.variablesReference)
      return true
    else:
      discard

  # Console input field
  if field.h > 0 and field.contains(point(e.x, e.y)):
    case e.kind
    of MouseDownEvent:
      panel.inputFocused = true
      panel.inputCursorPos = panel.inputText.len
      if panel.onInputFocus != nil:
        panel.onInputFocus()
      return true
    of MouseMoveEvent:
      panel.hoverStackRow = -1
      panel.hoverVarRow = -1
      return true
    else:
      discard

  if e.kind == MouseMoveEvent:
    panel.hoverStackRow = -1
    panel.hoverVarRow = -1

  true
