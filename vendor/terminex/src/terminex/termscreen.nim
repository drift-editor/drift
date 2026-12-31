## Terminal screen state independent of rendering and process transport.

import std/[sequtils, strutils, unicode]

import pkg/unicodedb/[properties, widths]

import ./ringbuffer

const
  DefaultTerminalColumns* = 80
  DefaultTerminalRows* = 24
  DefaultTerminalScrollback* = 10_000
  MaxTerminalRepeatCount* = 65_535 ## Bound the work performed by one REP command.

type
  TerminexColorKind* = enum
    tckDefault
    tckIndexed
    tckRgb

  TerminexColor* = object
    case kind*: TerminexColorKind
    of tckDefault:
      discard
    of tckIndexed:
      index*: uint8
    of tckRgb:
      red*, green*, blue*: uint8

  TerminexAttribute* = enum
    taBold
    taFaint
    taItalic
    taUnderline
    taDoubleUnderline
    taBlink
    taInverse
    taHidden
    taStrikethrough
    taOverline

  TerminexStyle* = object
    foreground*, background*, underlineColor*: TerminexColor
    attributes*: set[TerminexAttribute]
    hyperlink*: string

  TerminexCell* = object
    text*: string
    style*: TerminexStyle
    continuation*: bool

  TerminexLine* = seq[TerminexCell]

  TerminexPosition* = object
    row*, column*: int

  TerminexCursorShape* = enum
    tcsBlock
    tcsUnderline
    tcsBar

  TerminexMouseTracking* = enum
    tmtNone
    tmtX10
    tmtButton
    tmtAny

  TerminexMouseEncoding* = enum
    tmeX10
    tmeUtf8
    tmeSgr
    tmeUrxvt

  TerminexModes* = object
    insert*: bool
    origin*: bool
    autoWrap*: bool
    applicationCursorKeys*: bool
    applicationKeypad*: bool
    bracketedPaste*: bool
    focusReporting*: bool
    alternateScroll*: bool
    mouseTracking*: TerminexMouseTracking
    mouseEncoding*: TerminexMouseEncoding

  TerminexCursor* = object
    position*: TerminexPosition
    visible*: bool
    blinking*: bool
    shape*: TerminexCursorShape

  TerminexSavedState = object
    position: TerminexPosition
    style: TerminexStyle
    origin: bool
    wrapPending: bool

  ## A cell implementation accepted by `TerminexScreen`. Custom cell types
  ## supply the `initTerminalCell`, `cellText`, `cellStyle`, and
  ## `cellContinuation` accessors documented below.
  TerminexCellAdapter* = concept cell
    mixin initTerminalCell, cellText, cellStyle, cellContinuation
    var writable: typeof(cell)
    initTerminalCell(typeof(cell), "", initTerminalStyle()) is typeof(cell)
    cellText(cell) is string
    cellStyle(cell) is TerminexStyle
    cellContinuation(cell) is bool
    writable.cellText = ""
    writable.cellStyle = initTerminalStyle()
    writable.cellContinuation = false

  ## A line implementation accepted by `TerminexScreen`.
  TerminexLineAdapter*[Cell] = concept line
    mixin initTerminalLine, len, `[]`, `[]=`
    var writable: typeof(line)
    initTerminalLine(typeof(line), 1) is typeof(line)
    line.len is int
    line[0] is Cell
    writable[0] = line[0]

  ## A bounded scrollback container accepted by `TerminexScreen`.
  ##
  ## `initScrollback` receives the maximum retained line count. The container's
  ## `add` implementation is responsible for enforcing that capacity. A
  ## container may additionally implement `[]` to make `lineAtAbsolute`
  ## indexed rather than iterator-based.
  TerminexScrollbackAdapter*[Line] = concept scrollback
    mixin initScrollback, len, items, add, clear
    var writable: typeof(scrollback)
    var storedLine: Line
    initScrollback(typeof(scrollback), 0) is typeof(scrollback)
    scrollback.len is int
    for item in scrollback:
      item is Line
    writable.add(storedLine)
    writable.clear()

  TerminexScreen*[Cell = TerminexCell, Line = seq[Cell], Scrollback = RingBuffer[Line]] = object
    columns*, rows*: int
    cells: seq[Cell]
    scrollback: Scrollback
    wrapWidths: seq[int]
    scrollbackWrapWidths: RingBuffer[int]
    rowOrigin: int
    maxScrollback*: int
    scrollbackLinesAdded*: uint64 ## History append count, including evicted lines.
    scrollbackResetCount*: uint64 ## Changes when saved history is explicitly cleared.
    cursor*: TerminexCursor
    style*: TerminexStyle
    modes*: TerminexModes
    scrollTop*, scrollBottom*: int
    title*, iconName*, currentDirectory*: string
    pendingReplies: seq[string]
    clipboardText*: string
    clipboardRequestPending*: bool
    bellCount*: uint64
    alternateScreen*: bool
    generation*: uint64
    tabStops: seq[bool]
    saved: TerminexSavedState
    primaryCells: seq[Cell]
    primaryWrapWidths: seq[int]
    primaryRowOrigin: int
    primaryHistoryWrapWidth: int
    primaryHistoryLinesAdded: uint64
    primarySaved: TerminexSavedState
    wrapPending: bool
    lastPrintedText: string

const ZeroWidthCategories = ctgMn + ctgMe + ctgCf

func defaultTerminalColor*(): TerminexColor =
  TerminexColor(kind: tckDefault)

func indexedTerminalColor*(index: uint8): TerminexColor =
  TerminexColor(kind: tckIndexed, index: index)

func rgbTerminalColor*(red, green, blue: uint8): TerminexColor =
  TerminexColor(kind: tckRgb, red: red, green: green, blue: blue)

func `==`*(left, right: TerminexColor): bool =
  if left.kind != right.kind:
    return false
  case left.kind
  of tckDefault:
    true
  of tckIndexed:
    left.index == right.index
  of tckRgb:
    left.red == right.red and left.green == right.green and left.blue == right.blue

func initTerminalStyle*(): TerminexStyle =
  TerminexStyle(
    foreground: defaultTerminalColor(),
    background: defaultTerminalColor(),
    underlineColor: defaultTerminalColor(),
  )

func initTerminalCell*(text = "", style = initTerminalStyle()): TerminexCell =
  TerminexCell(text: text, style: style)

func initTerminalCell*(
    _: typedesc[TerminexCell], text = "", style = initTerminalStyle()
): TerminexCell =
  ## Default custom-cell constructor used by `TerminexScreen`.
  initTerminalCell(text, style)

func cellText*(cell: TerminexCell): string =
  cell.text

proc `cellText=`*(cell: var TerminexCell, text: string) =
  cell.text = text

func cellStyle*(cell: TerminexCell): TerminexStyle =
  cell.style

proc `cellStyle=`*(cell: var TerminexCell, style: TerminexStyle) =
  cell.style = style

func cellContinuation*(cell: TerminexCell): bool =
  cell.continuation

proc `cellContinuation=`*(cell: var TerminexCell, continuation: bool) =
  cell.continuation = continuation

func initTerminalLine*[Cell](_: typedesc[seq[Cell]], length: int): seq[Cell] =
  newSeq[Cell](length)

func initScrollback*[Line; Storage: RingBufferStorageAdapter[Line]](
    _: typedesc[RingBufferWithStorage[Line, Storage]], capacity: int
): RingBufferWithStorage[Line, Storage] =
  ## Initialize the default bounded scrollback implementation.
  initRingBuffer(RingBufferWithStorage[Line, Storage], capacity)

template makeCell(
    screen: typed, text = "", style = initTerminalStyle(), continuation = false
): untyped =
  mixin initTerminalCell, `cellContinuation=`
  block:
    var result = initTerminalCell(typeof(screen.cells[0]), text, style)
    result.cellContinuation = continuation
    result

static:
  doAssert TerminexCell is TerminexCellAdapter
  doAssert TerminexLine is TerminexLineAdapter[TerminexCell]
  doAssert RingBuffer[TerminexLine] is TerminexScrollbackAdapter[TerminexLine]

func initTerminalPosition*(row, column: int): TerminexPosition =
  TerminexPosition(row: row, column: column)

func initTerminalModes*(): TerminexModes =
  TerminexModes(autoWrap: true, mouseEncoding: tmeX10)

func initTerminalCursor*(): TerminexCursor =
  TerminexCursor(visible: true, blinking: true, shape: tcsBlock)

func cellIndex[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback], row, column: int
): int =
  ((screen.rowOrigin + row) mod screen.rows) * screen.columns + column

func lineWrapWidth*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback], row: int
): int =
  ## Number of cells before an automatic wrap, or -1 for a hard line end.
  if row notin 0 ..< screen.rows:
    return -1
  screen.wrapWidths[(screen.rowOrigin + row) mod screen.rows] - 1

proc setLineWrapWidth[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], row, width: int
) =
  if row in 0 ..< screen.rows:
    screen.wrapWidths[(screen.rowOrigin + row) mod screen.rows] = width + 1

func contains*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback], position: TerminexPosition
): bool =
  position.row in 0 ..< screen.rows and position.column in 0 ..< screen.columns

func cellAt*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback], row, column: int
): lent Cell =
  screen.cells[screen.cellIndex(row, column)]

func lineAt*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback], row: int
): Line =
  mixin initTerminalLine, `[]=`
  result = initTerminalLine(Line, screen.columns)
  for column in 0 ..< screen.columns:
    result[column] = screen.cellAt(row, column)

iterator scrollbackLines*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback]
): Line =
  mixin items
  for storedLine in screen.scrollback:
    yield storedLine

func scrollbackCount*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback]
): int =
  mixin len
  screen.scrollback.len

func totalLineCount*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback]
): int =
  ## Return the number of addressable scrollback and live-screen lines.
  mixin len
  screen.scrollback.len + screen.rows

func lineAtAbsolute*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback], index: int
): Line =
  ## Return a line from the combined scrollback and live-screen history.
  ##
  ## Scrollback occupies the first indexes and the current screen the last
  ## `rows` indexes. An out-of-range index returns an empty line.
  mixin `[]`, initTerminalLine, len, items
  if index < 0 or index >= screen.totalLineCount():
    return initTerminalLine(Line, 0)
  if index < screen.scrollback.len:
    when compiles(screen.scrollback[index]):
      return screen.scrollback[index]
    else:
      var currentIndex = 0
      for storedLine in screen.scrollback:
        if currentIndex == index:
          return storedLine
        inc currentIndex
      return initTerminalLine(Line, 0)
  screen.lineAt(index - screen.scrollback.len)

func lineWrapWidthAtAbsolute*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback], index: int
): int =
  ## The wrap width of a saved or live row, or -1 when it has a hard end.
  if index < 0 or index >= screen.totalLineCount():
    return -1
  if index < screen.scrollbackCount():
    return screen.scrollbackWrapWidths[index] - 1
  screen.lineWrapWidth(index - screen.scrollbackCount())

func pendingReplies*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback]
): seq[string] =
  screen.pendingReplies

proc takePendingReplies*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
): seq[string] =
  result = move(screen.pendingReplies)
  screen.pendingReplies = @[]

proc markChanged[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  inc screen.generation

proc ringBell*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  inc screen.bellCount
  screen.markChanged()

proc takeClipboardRequest*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
): string =
  ## Consume text requested by an OSC 52 clipboard-write sequence.
  if not screen.clipboardRequestPending:
    return
  screen.clipboardRequestPending = false
  screen.clipboardText

proc resetTabStops[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.tabStops = newSeq[bool](screen.columns)
  for column in 0 ..< screen.columns:
    screen.tabStops[column] = column > 0 and column mod 8 == 0

proc initTerminalScreen*[
    Cell: TerminexCellAdapter,
    Line: TerminexLineAdapter[Cell],
    Scrollback: TerminexScrollbackAdapter[Line],
](
    _: typedesc[TerminexScreen[Cell, Line, Scrollback]],
    columns = DefaultTerminalColumns,
    rows = DefaultTerminalRows,
    maxScrollback = DefaultTerminalScrollback,
): TerminexScreen[Cell, Line, Scrollback] =
  mixin initScrollback
  result.columns = max(columns, 1)
  result.rows = max(rows, 1)
  result.cells = newSeqWith(result.columns * result.rows, result.makeCell())
  result.wrapWidths = newSeq[int](result.rows)
  result.maxScrollback = max(maxScrollback, 0)
  result.scrollback = initScrollback(Scrollback, result.maxScrollback)
  result.scrollbackWrapWidths = initRingBuffer[int](result.maxScrollback)
  result.cursor = initTerminalCursor()
  result.style = initTerminalStyle()
  result.modes = initTerminalModes()
  result.scrollBottom = result.rows - 1
  result.resetTabStops()

proc initTerminalScreen*[Cell: TerminexCellAdapter](
    _: typedesc[Cell],
    columns = DefaultTerminalColumns,
    rows = DefaultTerminalRows,
    maxScrollback = DefaultTerminalScrollback,
): TerminexScreen[Cell, seq[Cell], RingBuffer[seq[Cell]]] =
  ## Construct a custom-cell screen with sequence-backed lines and ring scrollback.
  initTerminalScreen(
    TerminexScreen[Cell, seq[Cell], RingBuffer[seq[Cell]]], columns, rows, maxScrollback
  )

proc initTerminalScreen*(
    columns = DefaultTerminalColumns,
    rows = DefaultTerminalRows,
    maxScrollback = DefaultTerminalScrollback,
): TerminexScreen[TerminexCell, TerminexLine, RingBuffer[TerminexLine]] =
  ## Construct the default `TerminexCell`/`TerminexLine` screen.
  initTerminalScreen(
    TerminexScreen[TerminexCell, TerminexLine, RingBuffer[TerminexLine]],
    columns,
    rows,
    maxScrollback,
  )

proc setCell[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], row, column: int, cell: Cell
) =
  mixin cellText, cellContinuation
  if screen.contains(initTerminalPosition(row, column)):
    screen.cells[screen.cellIndex(row, column)] = cell
    if column == screen.columns - 1 and (cell.cellText.len > 0 or cell.cellContinuation):
      let wrapWidth = screen.lineWrapWidth(row)
      if wrapWidth >= 0 and column >= wrapWidth:
        screen.setLineWrapWidth(row, column + 1)

proc clearWideCell[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], row, column: int
) =
  mixin cellContinuation
  if not screen.contains(initTerminalPosition(row, column)):
    return
  let cell = screen.cellAt(row, column)
  if cell.cellContinuation and column > 0:
    screen.setCell(row, column - 1, screen.makeCell())
    screen.setCell(row, column, screen.makeCell())
  elif column + 1 < screen.columns and screen.cellAt(row, column + 1).cellContinuation:
    screen.setCell(row, column, screen.makeCell())
    screen.setCell(row, column + 1, screen.makeCell())

proc clearRange[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback],
    row, firstColumn, lastColumn: int,
) =
  if row notin 0 ..< screen.rows:
    return
  let
    first = clamp(firstColumn, 0, screen.columns - 1)
    last = clamp(lastColumn, 0, screen.columns - 1)
  if first > last:
    return
  if last == screen.columns - 1:
    screen.setLineWrapWidth(row, -1)
  screen.clearWideCell(row, first)
  screen.clearWideCell(row, last)
  for column in first .. last:
    screen.setCell(row, column, screen.makeCell(style = screen.style))

proc clearLine[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], row: int
) =
  screen.clearRange(row, 0, screen.columns - 1)
  screen.setLineWrapWidth(row, -1)

proc clearScrollback*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  ## Remove saved history without changing the live terminal screen.
  mixin len, clear
  if screen.scrollback.len == 0:
    return
  screen.scrollback.clear()
  screen.scrollbackWrapWidths.clear()
  inc screen.scrollbackResetCount
  screen.markChanged()

proc appendScrollback[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], line: sink Line, wrapWidth: int
) =
  mixin add, len
  let previousCount = screen.scrollback.len
  screen.scrollback.add(line)
  let retainedCount = screen.scrollback.len
  if retainedCount == 0:
    screen.scrollbackWrapWidths.clear()
  elif retainedCount == previousCount + 1 or
      (retainedCount == previousCount and retainedCount == screen.maxScrollback):
    screen.scrollbackWrapWidths.add(wrapWidth + 1)
  else:
    # A custom scrollback may retain fewer rows than the requested capacity.
    let previousWidths = move(screen.scrollbackWrapWidths)
    screen.scrollbackWrapWidths = initRingBuffer[int](screen.maxScrollback)
    let retainedPrevious = min(previousWidths.len, retainedCount - 1)
    for index in previousWidths.len - retainedPrevious ..< previousWidths.len:
      screen.scrollbackWrapWidths.add(previousWidths[index])
    screen.scrollbackWrapWidths.add(wrapWidth + 1)
  inc screen.scrollbackLinesAdded

proc replaceLine[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback],
    row: int,
    line: Line,
    wrapWidth: int,
) =
  mixin len, `[]`
  for column in 0 ..< screen.columns:
    screen.setCell(
      row,
      column,
      if column < line.len:
        line[column]
      else:
        screen.makeCell(),
    )

  screen.setLineWrapWidth(row, wrapWidth)

proc breakWrapBefore[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], row: int
) =
  if row > 0:
    screen.setLineWrapWidth(row - 1, -1)
  elif screen.scrollbackWrapWidths.len > 0:
    screen.scrollbackWrapWidths[screen.scrollbackWrapWidths.len - 1] = 0

proc scrollUpImpl[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback],
    count: int,
    preserveBottomWrap: bool,
) =
  let amount = min(max(count, 0), screen.scrollBottom - screen.scrollTop + 1)
  if amount == 0:
    return
  if screen.scrollTop == 0 and screen.scrollBottom == screen.rows - 1:
    for _ in 0 ..< amount:
      screen.appendScrollback(screen.lineAt(0), screen.lineWrapWidth(0))
      screen.rowOrigin = (screen.rowOrigin + 1) mod screen.rows
      screen.clearLine(screen.rows - 1)
      if not preserveBottomWrap:
        screen.breakWrapBefore(screen.rows - 1)
    if amount > 0:
      screen.markChanged()
    return
  if screen.scrollTop > 0:
    screen.setLineWrapWidth(screen.scrollTop - 1, -1)
  for _ in 0 ..< amount:
    # A partial region can still feed terminal history when anchored at row 0.
    # Inline TUIs use this to keep a live composer below finalized output.
    if screen.scrollTop == 0:
      screen.appendScrollback(screen.lineAt(0), screen.lineWrapWidth(0))
    for row in screen.scrollTop ..< screen.scrollBottom:
      screen.replaceLine(row, screen.lineAt(row + 1), screen.lineWrapWidth(row + 1))
    screen.clearLine(screen.scrollBottom)
    if not preserveBottomWrap:
      screen.breakWrapBefore(screen.scrollBottom)
  if amount > 0:
    screen.markChanged()

proc scrollUp*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], count = 1
) =
  screen.scrollUpImpl(count, false)

proc scrollDown*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], count = 1
) =
  let amount = min(max(count, 0), screen.scrollBottom - screen.scrollTop + 1)
  if amount == 0:
    return
  screen.breakWrapBefore(screen.scrollTop)
  if screen.scrollTop == 0 and screen.scrollBottom == screen.rows - 1:
    for _ in 0 ..< amount:
      screen.rowOrigin = (screen.rowOrigin + screen.rows - 1) mod screen.rows
      screen.clearLine(0)
      screen.setLineWrapWidth(screen.rows - 1, -1)
    if amount > 0:
      screen.markChanged()
    return
  if screen.scrollTop > 0:
    screen.setLineWrapWidth(screen.scrollTop - 1, -1)
  for _ in 0 ..< amount:
    for row in countdown(screen.scrollBottom, screen.scrollTop + 1):
      screen.replaceLine(row, screen.lineAt(row - 1), screen.lineWrapWidth(row - 1))
    screen.clearLine(screen.scrollTop)
    screen.setLineWrapWidth(screen.scrollBottom, -1)
  if amount > 0:
    screen.markChanged()

proc advanceLine[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], wrapWidth: int
) =
  let row = screen.cursor.position.row
  let canAdvance = row == screen.scrollBottom or row < screen.rows - 1
  screen.setLineWrapWidth(row, if canAdvance: wrapWidth else: -1)
  screen.wrapPending = false
  if row == screen.scrollBottom:
    screen.scrollUpImpl(1, wrapWidth >= 0)
  elif row < screen.rows - 1:
    inc screen.cursor.position.row
    screen.markChanged()
  else:
    screen.markChanged()

proc lineFeed*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.advanceLine(-1)

proc reverseIndex*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.wrapPending = false
  if screen.cursor.position.row == screen.scrollTop:
    screen.scrollDown()
  elif screen.cursor.position.row > 0:
    dec screen.cursor.position.row
    screen.markChanged()

proc carriageReturn*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.cursor.position.column = 0
  screen.wrapPending = false
  screen.markChanged()

proc nextLine*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.lineFeed()
  screen.carriageReturn()

proc backspace*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.wrapPending = false
  if screen.cursor.position.column > 0:
    dec screen.cursor.position.column
    screen.markChanged()

proc horizontalTab*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.wrapPending = false
  for column in screen.cursor.position.column + 1 ..< screen.columns:
    if screen.tabStops[column]:
      screen.cursor.position.column = column
      screen.markChanged()
      return
  screen.cursor.position.column = screen.columns - 1
  screen.markChanged()

proc setTabStop*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.tabStops[screen.cursor.position.column] = true

proc clearTabStop*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], all = false
) =
  if all:
    for tabStop in screen.tabStops.mitems:
      tabStop = false
  else:
    screen.tabStops[screen.cursor.position.column] = false

proc terminalRuneWidth*(rune: Rune): int =
  let value = rune.int
  if value < 0x20 or value in 0x7f .. 0x9f:
    return 0
  if rune.unicodeCategory in ZeroWidthCategories:
    return 0
  case rune.unicodeWidth
  of uwdtWide, uwdtFull: 2
  else: 1

proc insertCells*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], count = 1
) =
  let
    column = screen.cursor.position.column
    amount = min(max(count, 0), screen.columns - column)
  if amount == 0:
    return
  screen.clearWideCell(screen.cursor.position.row, column)
  screen.clearWideCell(screen.cursor.position.row, screen.columns - amount)
  for target in countdown(screen.columns - 1, column + amount):
    screen.setCell(
      screen.cursor.position.row,
      target,
      screen.cellAt(screen.cursor.position.row, target - amount),
    )
  screen.clearRange(screen.cursor.position.row, column, column + amount - 1)
  screen.markChanged()

proc deleteCells*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], count = 1
) =
  let
    column = screen.cursor.position.column
    amount = min(max(count, 0), screen.columns - column)
  if amount == 0:
    return
  screen.clearWideCell(screen.cursor.position.row, column)
  screen.clearWideCell(screen.cursor.position.row, column + amount - 1)
  for target in column ..< screen.columns - amount:
    screen.setCell(
      screen.cursor.position.row,
      target,
      screen.cellAt(screen.cursor.position.row, target + amount),
    )
  screen.clearRange(
    screen.cursor.position.row, screen.columns - amount, screen.columns - 1
  )
  screen.markChanged()

proc eraseCells*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], count = 1
) =
  let
    column = screen.cursor.position.column
    amount = clamp(count, 1, screen.columns - column)
  screen.clearRange(screen.cursor.position.row, column, column + amount - 1)
  screen.markChanged()

proc insertLines*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], count = 1
) =
  let row = screen.cursor.position.row
  if row notin screen.scrollTop .. screen.scrollBottom:
    return
  let amount = min(max(count, 1), screen.scrollBottom - row + 1)
  screen.breakWrapBefore(row)
  for target in countdown(screen.scrollBottom, row + amount):
    screen.replaceLine(
      target, screen.lineAt(target - amount), screen.lineWrapWidth(target - amount)
    )
  for target in row ..< row + amount:
    screen.clearLine(target)
  screen.setLineWrapWidth(screen.scrollBottom, -1)
  screen.markChanged()

proc deleteLines*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], count = 1
) =
  let row = screen.cursor.position.row
  if row notin screen.scrollTop .. screen.scrollBottom:
    return
  let amount = min(max(count, 1), screen.scrollBottom - row + 1)
  screen.breakWrapBefore(row)
  for target in row .. screen.scrollBottom - amount:
    screen.replaceLine(
      target, screen.lineAt(target + amount), screen.lineWrapWidth(target + amount)
    )
  for target in screen.scrollBottom - amount + 1 .. screen.scrollBottom:
    screen.clearLine(target)
  screen.markChanged()

proc attachCombiningRune[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], text: string
): bool =
  mixin cellText, `cellText=`, cellContinuation
  var
    row = screen.cursor.position.row
    column = screen.cursor.position.column - 1
  if screen.wrapPending:
    column = screen.columns - 1
  if column < 0 and row > 0:
    dec row
    column = screen.columns - 1
  if row < 0 or column < 0:
    return false
  if screen.cellAt(row, column).cellContinuation and column > 0:
    dec column
  let index = screen.cellIndex(row, column)
  if screen.cells[index].cellText.len == 0:
    return false
  var cell = screen.cells[index]
  cell.cellText = cell.cellText & text
  screen.cells[index] = cell
  screen.markChanged()
  true

proc writeText*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], text: string
) =
  mixin cellText, cellContinuation
  let runes = text.toRunes()
  if runes.len == 0:
    return
  let width = terminalRuneWidth(runes[0])
  if width == 0:
    discard screen.attachCombiningRune(text)
    return
  if screen.wrapPending and screen.modes.autoWrap:
    screen.cursor.position.column = 0
    screen.advanceLine(screen.columns)
  screen.wrapPending = false
  if width == 2 and screen.cursor.position.column == screen.columns - 1:
    if screen.modes.autoWrap:
      let
        finalCell = screen.cellAt(screen.cursor.position.row, screen.columns - 1)
        wrapWidth = (
          if finalCell.cellText.len > 0 or finalCell.cellContinuation:
            screen.columns
          else:
            screen.columns - 1
        )
      screen.cursor.position.column = 0
      screen.advanceLine(wrapWidth)
    else:
      return
  if screen.modes.insert:
    screen.insertCells(width)
  let
    row = screen.cursor.position.row
    column = screen.cursor.position.column
  screen.clearWideCell(row, column)
  screen.setCell(row, column, screen.makeCell(text, screen.style))
  if width == 2 and column + 1 < screen.columns:
    screen.clearWideCell(row, column + 1)
    screen.setCell(
      row, column + 1, screen.makeCell(style = screen.style, continuation = true)
    )
  screen.lastPrintedText = text
  if column + width >= screen.columns:
    screen.cursor.position.column = screen.columns - 1
    screen.wrapPending = screen.modes.autoWrap
  else:
    screen.cursor.position.column = column + width
  screen.markChanged()

proc repeatLastText*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], count = 1
) =
  if screen.lastPrintedText.len > 0:
    for _ in 0 ..< clamp(count, 1, MaxTerminalRepeatCount):
      screen.writeText(screen.lastPrintedText)

proc moveCursor*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], row, column: int
) =
  let rowMin = if screen.modes.origin: screen.scrollTop else: 0
  let rowMax =
    if screen.modes.origin:
      screen.scrollBottom
    else:
      screen.rows - 1
  screen.cursor.position = initTerminalPosition(
    rowMin + clamp(row, 0, rowMax - rowMin), clamp(column, 0, screen.columns - 1)
  )
  screen.wrapPending = false
  screen.markChanged()

proc moveCursorRelative*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], rows, columns: int
) =
  let
    rowMin = if screen.modes.origin: screen.scrollTop else: 0
    rowMax =
      if screen.modes.origin:
        screen.scrollBottom
      else:
        screen.rows - 1
  let row = screen.cursor.position.row
  screen.cursor.position.row = row + clamp(rows, rowMin - row, rowMax - row)
  let column = screen.cursor.position.column
  screen.cursor.position.column =
    column + clamp(columns, -column, screen.columns - 1 - column)
  screen.wrapPending = false
  screen.markChanged()

proc eraseInLine*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], mode: int
) =
  case mode
  of 0:
    screen.clearRange(
      screen.cursor.position.row, screen.cursor.position.column, screen.columns - 1
    )
  of 1:
    screen.clearRange(screen.cursor.position.row, 0, screen.cursor.position.column)
  of 2:
    screen.clearLine(screen.cursor.position.row)
  else:
    return
  screen.markChanged()

proc eraseInDisplay*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], mode: int
) =
  case mode
  of 0:
    screen.eraseInLine(0)
    for row in screen.cursor.position.row + 1 ..< screen.rows:
      screen.clearLine(row)
  of 1:
    for row in 0 ..< screen.cursor.position.row:
      screen.clearLine(row)
    screen.eraseInLine(1)
  of 2:
    for row in 0 ..< screen.rows:
      screen.clearLine(row)
  of 3:
    screen.clearScrollback()
    return
  else:
    return
  screen.markChanged()

proc setScrollRegion*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], top, bottom: int
) =
  if top >= 0 and top < bottom and bottom < screen.rows:
    screen.scrollTop = top
    screen.scrollBottom = bottom
  else:
    screen.scrollTop = 0
    screen.scrollBottom = screen.rows - 1
  screen.moveCursor(0, 0)

proc saveCursor*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.saved = TerminexSavedState(
    position: screen.cursor.position,
    style: screen.style,
    origin: screen.modes.origin,
    wrapPending: screen.wrapPending,
  )

proc restoreCursor*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  screen.cursor.position = screen.saved.position
  screen.style = screen.saved.style
  screen.modes.origin = screen.saved.origin
  screen.wrapPending = screen.saved.wrapPending
  screen.cursor.position.row = clamp(screen.cursor.position.row, 0, screen.rows - 1)
  screen.cursor.position.column =
    clamp(screen.cursor.position.column, 0, screen.columns - 1)
  screen.markChanged()

proc useAlternateScreen*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], enabled, saveRestore: bool
) =
  if enabled == screen.alternateScreen:
    return
  if enabled:
    if saveRestore:
      screen.saveCursor()
    screen.primaryHistoryLinesAdded = screen.scrollbackLinesAdded
    if screen.scrollbackWrapWidths.len > 0:
      let last = screen.scrollbackWrapWidths.len - 1
      screen.primaryHistoryWrapWidth = screen.scrollbackWrapWidths[last]
      screen.scrollbackWrapWidths[last] = 0
    screen.primaryCells = move(screen.cells)
    screen.primaryWrapWidths = move(screen.wrapWidths)
    screen.primaryRowOrigin = screen.rowOrigin
    screen.primarySaved = screen.saved
    screen.cells = newSeqWith(screen.columns * screen.rows, screen.makeCell())
    screen.wrapWidths = newSeq[int](screen.rows)
    screen.rowOrigin = 0
    screen.cursor.position = initTerminalPosition(0, 0)
    screen.wrapPending = false
    screen.alternateScreen = true
  else:
    if screen.scrollbackWrapWidths.len > 0:
      let last = screen.scrollbackWrapWidths.len - 1
      screen.scrollbackWrapWidths[last] = (
        if screen.scrollbackLinesAdded == screen.primaryHistoryLinesAdded:
          screen.primaryHistoryWrapWidth
        else:
          0
      )
    screen.cells = move(screen.primaryCells)
    screen.wrapWidths = move(screen.primaryWrapWidths)
    screen.primaryCells = @[]
    screen.rowOrigin = screen.primaryRowOrigin
    screen.primaryRowOrigin = 0
    screen.alternateScreen = false
    screen.saved = screen.primarySaved
    screen.wrapPending = false
  screen.scrollTop = 0
  screen.scrollBottom = screen.rows - 1
  if not enabled and saveRestore:
    screen.restoreCursor()
  screen.markChanged()

proc queueReply*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], reply: sink string
) =
  screen.pendingReplies.add reply

proc reset*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback]
) =
  let
    columns = screen.columns
    rows = screen.rows
    maxScrollback = screen.maxScrollback
    generation = screen.generation
    linesAdded = screen.scrollbackLinesAdded
    resets = screen.scrollbackResetCount
  screen = initTerminalScreen(
    TerminexScreen[Cell, Line, Scrollback], columns, rows, maxScrollback
  )
  screen.generation = generation + 1
  screen.scrollbackLinesAdded = linesAdded
  screen.scrollbackResetCount = resets + 1

proc resizeLine[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback], line: Line, columns: int
): Line =
  mixin initTerminalLine, len, `[]`, `[]=`, cellContinuation
  result = initTerminalLine(Line, columns)
  for column in 0 ..< columns:
    result[column] = screen.makeCell()
  for column in 0 ..< min(columns, line.len):
    result[column] = line[column]
  if columns > 0 and columns < line.len and line[columns].cellContinuation:
    result[columns - 1] = screen.makeCell()

proc resizeCells[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback],
    cells: seq[Cell],
    rowOrigin, oldColumns, oldRows, columns, rows: int,
): seq[Cell] =
  mixin initTerminalLine, `[]`, `[]=`
  result = newSeqWith(columns * rows, screen.makeCell())
  for row in 0 ..< min(oldRows, rows):
    var oldLine = initTerminalLine(Line, oldColumns)
    for column in 0 ..< oldColumns:
      oldLine[column] = cells[((rowOrigin + row) mod oldRows) * oldColumns + column]
    let line = screen.resizeLine(oldLine, columns)
    for column in 0 ..< columns:
      result[row * columns + column] = line[column]

proc resize*[Cell, Line, Scrollback](
    screen: var TerminexScreen[Cell, Line, Scrollback], columns, rows: int
) =
  let
    nextColumns = max(columns, 1)
    nextRows = max(rows, 1)
  if nextColumns == screen.columns and nextRows == screen.rows:
    return
  var nextWrapWidths = newSeq[int](nextRows)
  if nextColumns == screen.columns:
    for row in 0 ..< min(screen.rows, nextRows):
      nextWrapWidths[row] = screen.lineWrapWidth(row) + 1
    if nextRows < screen.rows:
      nextWrapWidths[^1] = 0
  else:
    screen.primaryHistoryWrapWidth = 0
    if screen.scrollbackWrapWidths.len > 0:
      screen.scrollbackWrapWidths[screen.scrollbackWrapWidths.len - 1] = 0
  screen.cells = screen.resizeCells(
    screen.cells, screen.rowOrigin, screen.columns, screen.rows, nextColumns, nextRows
  )
  screen.wrapWidths = move(nextWrapWidths)
  if screen.primaryCells.len > 0:
    var nextPrimaryWrapWidths = newSeq[int](nextRows)
    if nextColumns == screen.columns:
      for row in 0 ..< min(screen.rows, nextRows):
        nextPrimaryWrapWidths[row] =
          screen.primaryWrapWidths[(screen.primaryRowOrigin + row) mod screen.rows]
      if nextRows < screen.rows:
        nextPrimaryWrapWidths[^1] = 0
    screen.primaryWrapWidths = move(nextPrimaryWrapWidths)
    screen.primaryCells = screen.resizeCells(
      screen.primaryCells, screen.primaryRowOrigin, screen.columns, screen.rows,
      nextColumns, nextRows,
    )
  screen.rowOrigin = 0
  screen.primaryRowOrigin = 0
  screen.columns = nextColumns
  screen.rows = nextRows
  screen.cursor.position.row = clamp(screen.cursor.position.row, 0, nextRows - 1)
  screen.cursor.position.column =
    clamp(screen.cursor.position.column, 0, nextColumns - 1)
  screen.scrollTop = 0
  screen.scrollBottom = nextRows - 1
  screen.resetTabStops()
  screen.wrapPending = false
  screen.markChanged()

func lineText[Line](line: Line): string =
  mixin len, `[]`, cellText, cellContinuation
  for index in 0 ..< line.len:
    let cell = line[index]
    if not cell.cellContinuation:
      if cell.cellText.len > 0:
        result.add cell.cellText
      else:
        result.add ' '
  result = result.strip(leading = false, trailing = true, chars = {' '})

func plainText*[Cell, Line, Scrollback](
    screen: TerminexScreen[Cell, Line, Scrollback], includeScrollback = true
): string =
  mixin len, items
  var lines: seq[string]
  if includeScrollback and not screen.alternateScreen:
    for storedLine in screen.scrollback:
      lines.add storedLine.lineText()
  var lastContentRow = -1
  for row in 0 ..< screen.rows:
    let text = screen.lineAt(row).lineText()
    lines.add text
    if text.len > 0:
      lastContentRow = lines.high
  if lastContentRow < 0:
    if screen.scrollback.len == 0 or not includeScrollback:
      return ""
    lastContentRow = screen.scrollback.len - 1
  lines.setLen(lastContentRow + 1)
  lines.join("\n")
