## Owned values crossing the terminal worker boundary; no live session aliases.

import std/[deques, strutils]
import ./[compactscrollback, ringbuffer, termscreen, termsessions]

export compactscrollback, ringbuffer, termscreen, termsessions

type
  TerminalScreenSnapshot* = object
    ## Consumer-owned screen and compact history. It never runs a terminal parser.
    info*: TerminexScreenInfo
    maxScrollback*: int
    history: CompactScrollback[TerminexCell, TerminexLine]
    historyWrapWidths: Deque[int]
    lines: seq[TerminexLine]
    lineWrapWidths: seq[int]

  TerminalScreenUpdate* = object
    ## Owned live rows and history since an acknowledged screen snapshot.
    ## Apply in publication order to a cache belonging to the same session.
    info*: TerminexScreenInfo
    maxScrollback*: int
    historyStart*: uint64
    history*, lines*: seq[TerminexLine]
    historyWrapWidths*, lineWrapWidths*: seq[int]
    changedHistorySerial*: uint64
    changedHistoryWrapWidth*: int
    historyCountValid: bool

func columns*(screen: TerminalScreenSnapshot): int =
  screen.info.columns
func rows*(screen: TerminalScreenSnapshot): int =
  screen.info.rows
func cursor*(screen: TerminalScreenSnapshot): TerminexCursor =
  screen.info.cursor
func modes*(screen: TerminalScreenSnapshot): TerminexModes =
  screen.info.modes
func alternateScreen*(screen: TerminalScreenSnapshot): bool =
  screen.info.alternateScreen
func generation*(screen: TerminalScreenSnapshot): uint64 =
  screen.info.generation
func title*(screen: TerminalScreenSnapshot): string =
  screen.info.title
func currentDirectory*(screen: TerminalScreenSnapshot): string =
  screen.info.currentDirectory
func scrollbackCount*(screen: TerminalScreenSnapshot): int =
  screen.history.len
func totalLineCount*(screen: TerminalScreenSnapshot): int =
  screen.history.len + screen.lines.len

func lineAt*(screen: TerminalScreenSnapshot, row: int): TerminexLine =
  if row in 0 ..< screen.lines.len:
    result = screen.lines[row]

func lineAtAbsolute*(screen: TerminalScreenSnapshot, row: int): TerminexLine =
  if row in 0 ..< screen.history.len:
    result = screen.history[row]
  elif row >= screen.history.len:
    result = screen.lineAt(row - screen.history.len)

func lineWrapWidthAtAbsolute*(screen: TerminalScreenSnapshot, row: int): int =
  ## Number of cells before an automatic wrap, or -1 for a hard line end.
  if row < 0 or row >= screen.totalLineCount():
    return -1
  if row < screen.history.len:
    if row < screen.historyWrapWidths.len:
      return screen.historyWrapWidths[row] - 1
    return -1
  let liveRow = row - screen.history.len
  if liveRow < screen.lineWrapWidths.len:
    return screen.lineWrapWidths[liveRow] - 1
  -1

func cellAt*(screen: TerminalScreenSnapshot, row, column: int): TerminexCell =
  if row in 0 ..< screen.lines.len and column in 0 ..< screen.lines[row].len:
    result = screen.lines[row][column]

func lineText(line: TerminexLine): string =
  for cell in line:
    if not cell.continuation:
      result.add(if cell.text.len == 0: " " else: cell.text)
  result = result.strip(leading = false, trailing = true, chars = {' '})

func plainText*(screen: TerminalScreenSnapshot, includeScrollback = true): string =
  var lines: seq[string]
  if includeScrollback and not screen.alternateScreen:
    for line in screen.history.items:
      lines.add line.lineText()
  var lastContent = -1
  for line in screen.lines:
    lines.add line.lineText()
    if lines[^1].len > 0:
      lastContent = lines.high
  if lastContent < 0:
    if screen.alternateScreen or not includeScrollback or screen.history.len == 0:
      return
    lastContent = min(screen.history.len - 1, lines.high)
  lines.setLen(lastContent + 1)
  lines.join("\n")

proc applySnapshot*(
    screen: var TerminalScreenSnapshot, update: sink TerminalScreenUpdate
) =
  let info = update.info
  var added = screen.info.scrollbackLinesAdded
  if screen.maxScrollback != update.maxScrollback or
      screen.info.scrollbackResetCount != info.scrollbackResetCount or
      added < update.historyStart:
    screen.history =
      initCompactScrollback[TerminexCell, TerminexLine](update.maxScrollback)
    screen.historyWrapWidths = initDeque[int]()
    added = update.historyStart
  for index in int(added - update.historyStart) ..< update.history.len:
    screen.history.add(move(update.history[index]))
    if update.maxScrollback > 0:
      if screen.historyWrapWidths.len == update.maxScrollback:
        discard screen.historyWrapWidths.popFirst()
      screen.historyWrapWidths.addLast(
        if index < update.historyWrapWidths.len:
          update.historyWrapWidths[index]
        else:
          0
      )
  let excess = (
    if update.historyCountValid: max(screen.history.len - info.scrollbackCount, 0)
    else: 0
  )
  if excess > 0:
    screen.history.discardOldest(excess)
    for _ in 0 ..< min(excess, screen.historyWrapWidths.len):
      discard screen.historyWrapWidths.popFirst()
  let oldest = (
    if info.scrollbackLinesAdded >= uint64(screen.history.len):
      info.scrollbackLinesAdded - uint64(screen.history.len)
    else:
      0'u64
  )
  # Cumulative updates may overlap rows already applied to the cache. Their
  # cells are unchanged, but their wrap metadata can have changed meanwhile.
  for index in 0 ..< update.history.len:
    let serial = update.historyStart + uint64(index) + 1
    if serial > oldest and serial <= info.scrollbackLinesAdded:
      let destination = int(serial - oldest - 1)
      if destination < screen.historyWrapWidths.len:
        screen.historyWrapWidths[destination] = (
          if index < update.historyWrapWidths.len: update.historyWrapWidths[index]
          else: 0
        )
  if update.changedHistorySerial > oldest and
      update.changedHistorySerial <= info.scrollbackLinesAdded:
    let index = int(update.changedHistorySerial - oldest - 1)
    if index < screen.historyWrapWidths.len:
      screen.historyWrapWidths[index] = update.changedHistoryWrapWidth
  screen.maxScrollback = update.maxScrollback
  screen.info = info
  screen.lines = ensureMove update.lines
  screen.lineWrapWidths = ensureMove update.lineWrapWidths

proc captureScreenUpdate*[Scrollback](
    session: TerminexSession[TerminexCell, TerminexLine, Scrollback],
    acknowledged = default(TerminexScreenInfo),
): TerminalScreenUpdate =
  ## Copy on the session's owning thread. The result contains no live aliases.
  ## Keep the last applied screenInfo as `acknowledged`; omitted metadata copies
  ## all retained history. Updates are cumulative until acknowledgement.
  result.info = session.screenInfo()
  result.maxScrollback = session.screen().maxScrollback
  result.historyCountValid = true
  let oldest = result.info.scrollbackLinesAdded - uint64(result.info.scrollbackCount)
  result.historyStart =
    if acknowledged.scrollbackResetCount == result.info.scrollbackResetCount:
      max(oldest, acknowledged.scrollbackLinesAdded)
    else:
      oldest
  # A previously acknowledged tail can change and then become an interior row
  # before this update is captured.
  if acknowledged.scrollbackResetCount == result.info.scrollbackResetCount and
      acknowledged.scrollbackLinesAdded > oldest and
      acknowledged.scrollbackLinesAdded <= result.info.scrollbackLinesAdded:
    let index = int(acknowledged.scrollbackLinesAdded - oldest - 1)
    result.changedHistorySerial = acknowledged.scrollbackLinesAdded
    result.changedHistoryWrapWidth = session.lineWrapWidthAtAbsolute(index) + 1
  for row in int(result.historyStart - oldest) ..< result.info.scrollbackCount:
    result.history.add session.lineAtAbsolute(row)
    result.historyWrapWidths.add session.lineWrapWidthAtAbsolute(row) + 1
  for row in 0 ..< result.info.rows:
    let absoluteRow = result.info.scrollbackCount + row
    result.lines.add session.lineAtAbsolute(absoluteRow)
    result.lineWrapWidths.add session.lineWrapWidthAtAbsolute(absoluteRow) + 1

proc copyScreen*[Scrollback](
    session: TerminexSession[TerminexCell, TerminexLine, Scrollback]
): TerminalScreenSnapshot =
  ## Copy a session into a read-only cache without threads or a scheduler.
  result.applySnapshot(session.captureScreenUpdate())
