## Outline sidebar — lists LSP document symbols for the active file.

import uirelays
import uirelays/screen
import uirelays/input
import theme, icons
import ../services/lsp_client
import ../utils/text

const
  HeaderHeight = 30
  RowHeight = 22
  ScrollbarWidth = 6

type
  OutlinePanel* = ref object
    symbols*: seq[LSPSymbol]
    path*: string
    message*: string
    selectedIndex*: int
    hoverRow*: int
    hoverRefresh*: bool
    scrollTop*: int
    lastTextVersion*: int
    lastRequestTick*: int
    visibleRows*: int
    refreshBounds*: Rect
    onJump*: proc(line, col: int)  ## 0-based LSP line and character
    onRefresh*: proc()

proc newOutlinePanel*(): OutlinePanel =
  OutlinePanel(
    symbols: @[],
    message: "No file open",
    selectedIndex: -1,
    hoverRow: -1,
    lastTextVersion: -1
  )

proc symbolKindLabel*(kind: int): string =
  case kind
  of 1: "File"
  of 2: "Module"
  of 3: "Namespace"
  of 4: "Package"
  of 5: "Class"
  of 6: "Method"
  of 7: "Property"
  of 8: "Field"
  of 9: "Constructor"
  of 10: "Enum"
  of 11: "Interface"
  of 12: "Function"
  of 13: "Variable"
  of 14: "Constant"
  of 15: "String"
  of 16: "Number"
  of 17: "Boolean"
  of 18: "Array"
  of 19: "Object"
  of 20: "Key"
  of 21: "Null"
  of 22: "EnumMember"
  of 23: "Struct"
  of 24: "Event"
  of 25: "Operator"
  of 26: "TypeParam"
  else: "Symbol"

proc setSymbols*(panel: OutlinePanel, path: string, symbols: seq[LSPSymbol]) =
  if panel.path != path:
    panel.scrollTop = 0
    panel.selectedIndex = if symbols.len > 0: 0 else: -1
  panel.path = path
  panel.symbols = symbols
  if panel.symbols.len == 0:
    panel.selectedIndex = -1
  elif panel.selectedIndex < 0 or panel.selectedIndex >= panel.symbols.len:
    panel.selectedIndex = 0
  panel.scrollTop = clamp(panel.scrollTop, 0, max(0, panel.symbols.len - max(1, panel.visibleRows)))

proc jumpToSelection(panel: OutlinePanel) =
  if panel.selectedIndex >= 0 and panel.selectedIndex < panel.symbols.len and
     panel.onJump != nil:
    let pos = panel.symbols[panel.selectedIndex].range.start
    panel.onJump(pos.line, pos.character)

proc rowAtY(panel: OutlinePanel, bounds: Rect, y: int): int =
  if y < bounds.y + HeaderHeight or y >= bounds.y + bounds.h:
    return -1
  let idx = panel.scrollTop + (y - (bounds.y + HeaderHeight)) div RowHeight
  if idx >= 0 and idx < panel.symbols.len: idx else: -1

proc render*(panel: OutlinePanel, bounds: Rect, font: Font) =
  let bg = currentTheme.getColor(tcSurface)
  let bgHover = currentTheme.getColor(tcSurfaceHover)
  let borderC = currentTheme.getColor(tcBorder)
  let textC = currentTheme.getColor(tcText)
  let textMuted = currentTheme.getColor(tcTextSecondary)

  fillRect(bounds, bg)
  fillRect(rect(bounds.x + bounds.w - 1, bounds.y, 1, bounds.h), borderC)

  panel.refreshBounds = rect(bounds.x + bounds.w - 26, bounds.y + 5, 20, 20)
  discard drawText(font, bounds.x + 8, bounds.y + 7, "Outline", textC, color(0, 0, 0, 0))
  if panel.hoverRefresh:
    fillRect(panel.refreshBounds, bgHover)
  drawIconCentered(iiRefresh, panel.refreshBounds)
  fillRect(rect(bounds.x, bounds.y + HeaderHeight - 1, bounds.w, 1), borderC)

  let contentH = max(0, bounds.h - HeaderHeight)
  panel.visibleRows = max(1, contentH div RowHeight)
  let maxScroll = max(0, panel.symbols.len - panel.visibleRows)
  panel.scrollTop = clamp(panel.scrollTop, 0, maxScroll)

  let contentBounds = rect(bounds.x, bounds.y + HeaderHeight, bounds.w, contentH)
  saveState()
  setClipRect(contentBounds)

  if panel.symbols.len == 0:
    let msg = truncateText(panel.message, font, max(8, bounds.w - 16))
    discard drawText(font, bounds.x + 8, bounds.y + HeaderHeight + 8, msg, textMuted, color(0, 0, 0, 0))
  else:
    let rowW = max(0, bounds.w - (if maxScroll > 0: ScrollbarWidth else: 0))
    let lastVisible = min(panel.symbols.len, panel.scrollTop + panel.visibleRows)
    for i in panel.scrollTop ..< lastVisible:
      let s = panel.symbols[i]
      let rowY = bounds.y + HeaderHeight + (i - panel.scrollTop) * RowHeight
      let rowBounds = rect(bounds.x, rowY, rowW, RowHeight)
      if i == panel.selectedIndex:
        fillRect(rowBounds, bgHover)
        fillRect(rect(rowBounds.x, rowBounds.y, 2, rowBounds.h), currentTheme.getColor(tcAccent))
      elif i == panel.hoverRow:
        fillRect(rowBounds, color(255, 255, 255, 14))

      let lineText = $(s.range.start.line + 1)
      let lineW = measureText(font, lineText).w
      let lineX = rowBounds.x + rowW - lineW - 8
      let kindText = symbolKindLabel(s.kind)
      let kindX = rowBounds.x + 8 + min(s.depth, 6) * 12
      let kindW = measureText(font, kindText).w
      let nameX = kindX + kindW + 6
      let nameMaxW = max(8, lineX - nameX - 4)
      let nameText = truncateText(s.name, font, nameMaxW)
      discard drawText(font, kindX, rowY + 3, kindText, textMuted, color(0, 0, 0, 0))
      discard drawText(font, nameX, rowY + 3, nameText, textC, color(0, 0, 0, 0))
      discard drawText(font, lineX, rowY + 3, lineText, textMuted, color(0, 0, 0, 0))

    if maxScroll > 0:
      let gripH = max(20, contentH * panel.visibleRows div panel.symbols.len)
      let gripY = bounds.y + HeaderHeight + (contentH - gripH) * panel.scrollTop div maxScroll
      fillRect(rect(bounds.x + bounds.w - ScrollbarWidth - 1, gripY, ScrollbarWidth - 2, gripH),
               currentTheme.getColor(tcBorder))

  restoreState()

proc handleMouse*(panel: OutlinePanel, e: Event, bounds: Rect): bool =
  if e.kind == MouseMoveEvent:
    panel.hoverRefresh = panel.refreshBounds.contains(point(e.x, e.y))
    panel.hoverRow = if panel.hoverRefresh: -1 else: panel.rowAtY(bounds, e.y)
    return true
  if e.kind == MouseWheelEvent:
    let maxScroll = max(0, panel.symbols.len - max(1, panel.visibleRows))
    panel.scrollTop = clamp(panel.scrollTop - e.y, 0, maxScroll)
    return true
  if e.kind == MouseDownEvent:
    if panel.refreshBounds.contains(point(e.x, e.y)):
      if panel.onRefresh != nil: panel.onRefresh()
      return true
    let row = panel.rowAtY(bounds, e.y)
    if row >= 0:
      panel.selectedIndex = row
      panel.jumpToSelection()
    return true
  false

proc handleKey*(panel: OutlinePanel, e: Event): bool =
  if e.kind != KeyDownEvent:
    return false
  case e.key
  of KeyUp:
    if panel.symbols.len > 0:
      panel.selectedIndex = max(0, panel.selectedIndex - 1)
      if panel.selectedIndex < panel.scrollTop:
        panel.scrollTop = panel.selectedIndex
    return true
  of KeyDown:
    if panel.symbols.len > 0:
      panel.selectedIndex = min(panel.symbols.len - 1, panel.selectedIndex + 1)
      if panel.selectedIndex >= panel.scrollTop + panel.visibleRows:
        panel.scrollTop = panel.selectedIndex - panel.visibleRows + 1
    return true
  of KeyHome:
    if panel.symbols.len > 0:
      panel.selectedIndex = 0
      panel.scrollTop = 0
    return true
  of KeyEnd:
    if panel.symbols.len > 0:
      panel.selectedIndex = panel.symbols.len - 1
      panel.scrollTop = max(0, panel.symbols.len - max(1, panel.visibleRows))
    return true
  of KeyEnter:
    panel.jumpToSelection()
    return true
  else:
    return false
