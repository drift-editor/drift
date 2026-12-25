## Diagnostics panel — displays LSP publishDiagnostics grouped by file.

import std/[tables, os, algorithm, sets, strutils, uri]
import uirelays
import uirelays/screen
import uirelays/input
import theme, icons
import ../utils/text

# LSP severity levels
const
  SeverityError*   = 1
  SeverityWarning* = 2
  SeverityInfo*    = 3
  SeverityHint*    = 4

# Row heights
const
  DpGroupHeight* = 26
  DpEntryHeight* = 22

type
  DiagnosticEntry* = object
    uri*:      string
    severity*: int    ## LSP severity: 1=Error 2=Warning 3=Info 4=Hint
    message*:  string
    source*:   string
    line*:     int    ## 0-based
    col*:      int    ## 0-based

  DiagnosticStore* = object
    data*: Table[string, seq[DiagnosticEntry]]

  RowKind = enum rkGroup, rkEntry
  Row = object
    kind:  RowKind
    uri:   string
    entry: DiagnosticEntry  ## only valid for rkEntry

  DiagnosticsPanel* = ref object
    store*:           DiagnosticStore
    scrollOffset*:    int
    collapsedGroups*: HashSet[string]
    hoverRow*:        int  ## flat row index into the rendered list; -1 = none
    onNavigate*:      proc(uri: string; line, col: int)  ## col is 0-based per LSP
    cachedRows:       seq[Row]
    rowsDirty:        bool

# Store

proc update*(store: var DiagnosticStore; uri: string; entries: seq[DiagnosticEntry]) =
  ## Replace entries for uri. Deletes the key when entries is empty.
  if entries.len == 0: store.data.del(uri)
  else: store.data[uri] = entries

proc dirty*(panel: DiagnosticsPanel) =
  panel.rowsDirty = true

proc severityCounts*(store: DiagnosticStore): tuple[errors, warnings, infos, hints: int] =
  for entries in store.data.values:
    for e in entries:
      case e.severity
      of SeverityError: inc result.errors
      of SeverityWarning: inc result.warnings
      of SeverityInfo: inc result.infos
      of SeverityHint: inc result.hints
      else: discard

proc errorCount*(store: DiagnosticStore): int =
  store.severityCounts().errors

proc warningCount*(store: DiagnosticStore): int =
  store.severityCounts().warnings

# Panel lifecycle

proc newDiagnosticsPanel*(): DiagnosticsPanel =
  DiagnosticsPanel(
    store:           DiagnosticStore(),
    scrollOffset:    0,
    collapsedGroups: initHashSet[string](),
    hoverRow:        -1,
    onNavigate:      nil,
    cachedRows:      @[],
    rowsDirty:        true
  )

proc update*(panel: DiagnosticsPanel; uri: string; entries: seq[DiagnosticEntry]) =
  panel.store.update(uri, entries)
  panel.dirty()

# Helpers

proc severityColor(severity: int): Color =
  case severity
  of SeverityError:   currentTheme.getColor(tcError)
  of SeverityWarning: currentTheme.getColor(tcWarning)
  of SeverityInfo:    currentTheme.getColor(tcInfo)
  else:               currentTheme.getColor(tcTextSecondary)

proc hasError(entries: seq[DiagnosticEntry]): bool =
  for e in entries:
    if e.severity == SeverityError: return true

proc sortedUris(store: DiagnosticStore): seq[string] =
  ## Files with at least one error sort before warning-only files, then alphabetically.
  for uri in store.data.keys: result.add(uri)
  result.sort(proc(a, b: string): int =
    let ae = hasError(store.data[a])
    let be = hasError(store.data[b])
    if ae != be: return (if ae: -1 else: 1)
    cmp(a, b))

proc sortedEntries(entries: seq[DiagnosticEntry]): seq[DiagnosticEntry] =
  result = entries
  result.sort(proc(a, b: DiagnosticEntry): int =
    if a.severity != b.severity: return cmp(a.severity, b.severity)
    cmp(a.line, b.line))

# Row list

proc buildRows(panel: DiagnosticsPanel): seq[Row] =
  if not panel.rowsDirty and panel.cachedRows.len > 0:
    return panel.cachedRows
  for uri in sortedUris(panel.store):
    result.add(Row(kind: rkGroup, uri: uri))
    if uri notin panel.collapsedGroups:
      for e in sortedEntries(panel.store.data[uri]):
        result.add(Row(kind: rkEntry, uri: uri, entry: e))
  panel.cachedRows = result
  panel.rowsDirty = false

proc allEntries*(panel: DiagnosticsPanel): seq[DiagnosticEntry] =
  for r in buildRows(panel):
    if r.kind == rkEntry:
      result.add(r.entry)

proc rowIndexAt(panel: DiagnosticsPanel; y: int; bounds: Rect): int =
  result = -1
  let relY = y - bounds.y + panel.scrollOffset
  if relY < 0: return -1
  var cumH = 0
  for i, r in buildRows(panel):
    let rowH = if r.kind == rkGroup: DpGroupHeight else: DpEntryHeight
    if relY >= cumH and relY < cumH + rowH:
      return i
    cumH += rowH

proc entryAt*(panel: DiagnosticsPanel; x, y: int; bounds: Rect): tuple[found: bool, entry: DiagnosticEntry] =
  if not bounds.contains(point(x, y)): return
  let idx = panel.rowIndexAt(y, bounds)
  let rows = buildRows(panel)
  if idx >= 0 and idx < rows.len and rows[idx].kind == rkEntry:
    result = (true, rows[idx].entry)

proc severityLabel(severity: int): string =
  case severity
  of SeverityError: "error"
  of SeverityWarning: "warning"
  of SeverityInfo: "information"
  else: "hint"

proc diagnosticPath(uri: string): string =
  result = uri
  if result.startsWith("file://"):
    result = result[7..^1]
    when defined(windows):
      if result.len >= 3 and result[0] == '/' and result[2] == ':':
        result = result[1..^1]
  result = decodeUrl(result, decodePlus = false)

proc formatDiagnosticsPrompt*(entries: seq[DiagnosticEntry]): string =
  if entries.len == 0: return
  result = (if entries.len == 1:
    "Please investigate and fix this problem in the workspace:\n\n"
  else:
    "Please investigate and fix these " & $entries.len & " problems in the workspace:\n\n")
  var lines: seq[string] = @[]
  for e in entries:
    lines.add("- `" & diagnosticPath(e.uri) & ":" & $(e.line + 1) & ":" & $(e.col + 1) &
      "` (" & severityLabel(e.severity) & "): " & e.message)
  result.add(lines.join("\n"))

# Render

proc render*(panel: DiagnosticsPanel; bounds: Rect; font: Font; uiFont: Font) =
  let bg        = currentTheme.getColor(tcSurface)
  let bgHover   = currentTheme.getColor(tcSurfaceHover)
  let borderC   = currentTheme.getColor(tcBorder)
  let textC     = currentTheme.getColor(tcText)
  let textMuted = currentTheme.getColor(tcTextSecondary)

  fillRect(bounds, bg)
  fillRect(rect(bounds.x + bounds.w - 1, bounds.y, 1, bounds.h), borderC)

  let fm = uiFont.getFontMetrics()

  if panel.store.data.len == 0:
    let msg  = "No problems detected"
    let msgW = measureText(uiFont, msg).w
    discard drawText(uiFont,
      bounds.x + (bounds.w - msgW) div 2,
      bounds.y + (bounds.h - fm.lineHeight) div 2,
      msg, textMuted, color(0, 0, 0, 0))
    return

  let rows = buildRows(panel)

  var contentH = 0
  for r in rows:
    contentH += (if r.kind == rkGroup: DpGroupHeight else: DpEntryHeight)
  panel.scrollOffset = min(panel.scrollOffset, max(0, contentH - bounds.h))

  saveState()
  setClipRect(bounds)

  var y    = bounds.y - panel.scrollOffset
  var rowI = 0

  for r in rows:
    let rowH      = if r.kind == rkGroup: DpGroupHeight else: DpEntryHeight
    let rowBounds = rect(bounds.x, y, bounds.w, rowH)
    let textY     = y + (rowH - fm.lineHeight) div 2

    if rowI == panel.hoverRow:
      fillRect(rowBounds, bgHover)

    if r.kind == rkGroup:
      let collapsed = r.uri in panel.collapsedGroups
      drawIcon(if collapsed: iiChevronRight else: iiChevronDown, bounds.x + 6, y + 5)

      let fileName = extractFilename(r.uri)
      let dirPart  = parentDir(r.uri)
      let nameX    = bounds.x + 26
      let nameW    = measureText(uiFont, fileName).w
      discard drawText(uiFont, nameX, textY, fileName, textC, color(0, 0, 0, 0))

      if dirPart.len > 0 and dirPart != ".":
        let pathX    = nameX + nameW + 6
        let maxPathW = bounds.w - (pathX - bounds.x) - 40
        discard drawText(uiFont, pathX, textY,
          truncateText(dirPart, uiFont, maxPathW), textMuted, color(0, 0, 0, 0))

      let cntText = "(" & $panel.store.data[r.uri].len & ")"
      discard drawText(uiFont,
        bounds.x + bounds.w - measureText(uiFont, cntText).w - 8,
        textY, cntText, textMuted, color(0, 0, 0, 0))

    else:
      let e      = r.entry
      let sevCol = severityColor(e.severity)
      let dotX   = bounds.x + 28
      let dotY   = y + (DpEntryHeight - 8) div 2
      fillRect(rect(dotX, dotY, 8, 8), sevCol)

      let msgX    = dotX + 14
      let locText = $(e.line + 1) & ":" & $(e.col + 1)
      let locW    = measureText(uiFont, locText).w
      let srcW    = if e.source.len > 0: measureText(uiFont, e.source).w + 6 else: 0
      let maxMsgW = bounds.w - (msgX - bounds.x) - locW - srcW - 16
      discard drawText(uiFont, msgX, textY,
        truncateText(e.message, uiFont, maxMsgW), textC, color(0, 0, 0, 0))

      if e.source.len > 0:
        discard drawText(uiFont,
          bounds.x + bounds.w - locW - srcW - 8,
          textY, e.source, textMuted, color(0, 0, 0, 0))

      discard drawText(uiFont,
        bounds.x + bounds.w - locW - 8,
        textY, locText, textMuted, color(0, 0, 0, 0))

    y    += rowH
    rowI += 1

  restoreState()

# Mouse handling

proc handleMouse*(panel: DiagnosticsPanel; e: Event; bounds: Rect): bool =
  ## Returns true when the event was consumed.
  if e.kind == MouseWheelEvent:
    let rows = buildRows(panel)
    var contentH = 0
    for r in rows: contentH += (if r.kind == rkGroup: DpGroupHeight else: DpEntryHeight)
    let maxScroll = max(0, contentH - bounds.h)
    panel.scrollOffset = clamp(panel.scrollOffset - e.y * DpEntryHeight, 0, maxScroll)
    return true

  if not bounds.contains(point(e.x, e.y)):
    if e.kind == MouseMoveEvent: panel.hoverRow = -1
    return false

  let rows = buildRows(panel)
  let hitRow = panel.rowIndexAt(e.y, bounds)

  case e.kind
  of MouseMoveEvent:
    panel.hoverRow = hitRow
    return true
  of MouseDownEvent:
    if e.button != LeftButton: return false
    if hitRow < 0 or hitRow >= rows.len: return false
    let r = rows[hitRow]
    if r.kind == rkGroup:
      if r.uri in panel.collapsedGroups: panel.collapsedGroups.excl(r.uri)
      else: panel.collapsedGroups.incl(r.uri)
      panel.dirty()
    else:
      if panel.onNavigate != nil:
        panel.onNavigate(r.entry.uri, r.entry.line, r.entry.col)
    return true
  else:
    discard

  false
