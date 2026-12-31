## Full terminal emulator view backed by terminex.
## Owns a persistent shell session on a PTY (POSIX) / ConPTY (Windows),
## maintains a cell grid, and draws with uirelays primitives.

import std/[math, os, strutils, times]
when defined(posix):
  import std/posix
import uirelays/[coords, screen, input]
import terminex
import ../ui/theme

const
  PadX = 4
  PadY = 3
  TransBg = color(0, 0, 0, 0)

type
  VTermSession* = TerminexSession[TerminexCell, TerminexLine, RingBuffer[TerminexLine]]

  VTermView* = object
    font: Font
    session*: VTermSession
    cwd*: string
    failed: string
    lastArea: coords.Rect
    cwExact: float
    cellH: int
    scrollOffset: int
    selecting: bool
    selAnchorAbs, selAnchorCol: int
    selCaretAbs, selCaretCol: int
    hasSel: bool
    copyOnSelect*: bool
    trackingDown: bool
    trackingBtn: TerminexMouseButton

  RunKey = object
    fg, bg, ul: Color
    underline, strike: bool
    style: FontStyles

proc cellMetrics(font: Font): tuple[cw: float, h: int] =
  # Measure a long ASCII run so ceil() rounding in the backend measureText
  # averages out (single-cell measure overstates fractional advances).
  let sample = repeat('0', 128)
  let w = measureText(font, sample).w.float / 128.0
  (max(1.0, w), max(1, getFontMetrics(font).lineHeight))

proc gridSize(area: coords.Rect, cw: float, ch: int): tuple[cols, rows: int] =
  (max(2, int(float(area.w - 2 * PadX) / cw)),
   max(1, (area.h - 2 * PadY) div ch))

proc colX(area: coords.Rect, cw: float, col: int): int =
  area.x + PadX + int(round(float(col) * cw))

proc createVTermView*(font: Font): VTermView =
  let (cw, ch) = cellMetrics(font)
  result = VTermView(font: font, cwExact: cw, cellH: ch,
                     lastArea: rect(0, 0, int(80.0 * cw) + 2 * PadX, 24 * ch + 2 * PadY))

proc isRunning*(v: VTermView): bool =
  v.session != nil and v.session.running()

proc hasSession*(v: VTermView): bool =
  v.session != nil

proc shutdown*(v: var VTermView) =
  if v.session != nil:
    v.session.close()
    v.session = nil
  v.selecting = false
  v.trackingDown = false
  v.hasSel = false
  v.scrollOffset = 0

proc defaultShellPath(): string =
  when defined(posix):
    let pw = posix.getpwuid(posix.getuid())
    if pw != nil and pw.pw_shell != nil and pw.pw_shell[0] != '\0':
      return $pw.pw_shell
  let envShell = getEnv("SHELL")
  if envShell.len > 0:
    return envShell
  when defined(macosx): "/bin/zsh" else: "/bin/sh"

proc spawnSession(v: var VTermView; area: coords.Rect; cwd: string) =
  let (cw, ch) = cellMetrics(v.font)
  v.cwExact = cw
  v.cellH = ch
  let (cols, rows) = gridSize(area, cw, ch)
  v.lastArea = area
  if cwd.len > 0:
    v.cwd = cwd
  var s = newTerminalSession(columns = cols, rows = rows)
  let dir = if v.cwd.len > 0: v.cwd else: os.getCurrentDir()
  let sh = defaultShellPath()
  let opts = initTerminalSpawnOptions(shell = sh, workingDirectory = dir,
    environment = @[initTerminalEnvironmentVariable("SHELL", sh)],
    terminalProgram = "Drift")
  try:
    s.start(opts)
    v.session = s
    v.failed.setLen(0)
    v.scrollOffset = 0
  except CatchableError as e:
    v.failed = e.msg
    try: s.close() except CatchableError: discard

proc ensureStarted*(v: var VTermView; area: coords.Rect; cwd = "") =
  if v.session == nil:
    v.spawnSession(area, cwd)

proc restart*(v: var VTermView; cwd = "") =
  v.shutdown()
  v.spawnSession(v.lastArea, if cwd.len > 0: cwd else: v.cwd)

proc poll*(v: var VTermView): bool =
  if v.session == nil:
    return false
  let r = v.session.poll(timeBudget = initDuration(milliseconds = 2))
  let clip = v.session.takeClipboardRequest()
  if clip.len > 0:
    putClipboardText(clip)
  let sbCount = v.session.screenInfo().scrollbackCount
  v.scrollOffset = clamp(v.scrollOffset, 0, sbCount)
  result = r.screenChanged

proc clearScrollback*(v: var VTermView) =
  if v.session != nil:
    v.session.clearScrollback()
  v.scrollOffset = 0
  v.hasSel = false

proc cancelSelection*(v: var VTermView) =
  v.selecting = false

proc cancelPointerInteraction*(v: var VTermView) =
  v.cancelSelection()

proc writeSession(v: var VTermView; data: string) =
  if v.session != nil and v.session.running() and data.len > 0:
    try:
      v.session.write(data)
    except CatchableError:
      discard

proc clearTerminal*(v: var VTermView) =
  v.clearScrollback()
  v.hasSel = false
  if v.session != nil and v.session.running():
    v.writeSession("\x0c")

proc hasSelection*(v: VTermView): bool =
  v.hasSel and (v.selAnchorAbs, v.selAnchorCol) != (v.selCaretAbs, v.selCaretCol)

proc normSelection(v: VTermView): tuple[l1, c1, l2, c2: int] =
  if (v.selAnchorAbs, v.selAnchorCol) < (v.selCaretAbs, v.selCaretCol):
    (v.selAnchorAbs, v.selAnchorCol, v.selCaretAbs, v.selCaretCol)
  else:
    (v.selCaretAbs, v.selCaretCol, v.selAnchorAbs, v.selAnchorCol)

proc selectedText*(v: VTermView): string =
  if not v.hasSelection() or v.session == nil:
    return ""
  let (l1, c1, l2, c2) = v.normSelection()
  let total = v.session.screenInfo().totalLineCount
  let endL = min(l2, total - 1)
  for ln in max(0, l1) .. endL:
    let line = v.session.lineAtAbsolute(ln)
    let startC = if ln == l1: max(0, c1) else: 0
    let stopC = if ln == l2: min(line.len, max(0, c2)) else: line.len
    var row = ""
    for c in startC ..< stopC:
      if c >= line.len: break
      if line[c].continuation: continue
      row.add line[c].text
    row = row.strip(leading = false, trailing = true)
    if ln > l1:
      result.add "\n"
    result.add row

proc copySelection*(v: var VTermView) =
  let s = v.selectedText()
  if s.len > 0:
    putClipboardText(s)

proc paste*(v: var VTermView) =
  if v.session == nil or not v.session.running():
    return
  let clip = getClipboardText()
  if clip.len == 0:
    return
  v.scrollOffset = 0
  v.hasSel = false
  let modes = v.session.screenInfo().modes
  v.writeSession(terminalPasteInput(clip, modes))

proc indexedTermColor(index: uint8): Color =
  const Base16 = [
    (0, 0, 0), (205, 0, 0), (0, 205, 0), (205, 205, 0),
    (0, 0, 238), (205, 0, 205), (0, 205, 205), (229, 229, 229),
    (127, 127, 127), (255, 0, 0), (0, 255, 0), (255, 255, 0),
    (92, 92, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255)]
  let i = int(index)
  if i < 16:
    return color(Base16[i][0].uint8, Base16[i][1].uint8, Base16[i][2].uint8, 255)
  elif i < 232:
    let n = i - 16
    let r6 = n div 36
    let g6 = (n div 6) mod 6
    let b6 = n mod 6
    let rv = if r6 == 0: 0 else: 55 + 40 * r6
    let gv = if g6 == 0: 0 else: 55 + 40 * g6
    let bv = if b6 == 0: 0 else: 55 + 40 * b6
    return color(rv.uint8, gv.uint8, bv.uint8, 255)
  else:
    let g = 8 + 10 * (i - 232)
    return color(g.uint8, g.uint8, g.uint8, 255)

proc resolveColor(c: TerminexColor; def: Color; bright = false): Color =
  case c.kind
  of tckDefault:
    result = def
  of tckIndexed:
    let idx = if bright and c.index < 8: c.index + 8 else: c.index
    result = indexedTermColor(idx)
  of tckRgb:
    result = color(c.red, c.green, c.blue, 255)

proc resolvedStyle(st: TerminexStyle; defFg, defBg: Color; selected: bool): RunKey =
  let bold = taBold in st.attributes
  var fg = resolveColor(st.foreground, defFg, false)
  var bg = resolveColor(st.background, defBg, false)
  if taInverse in st.attributes:
    swap(fg, bg)
  if taFaint in st.attributes:
    fg = color(uint8((int(fg.r) + int(bg.r)) div 2),
               uint8((int(fg.g) + int(bg.g)) div 2),
               uint8((int(fg.b) + int(bg.b)) div 2), 255)
  if selected:
    bg = currentTheme.getColor(tcAccent)
    fg = defBg
  if taHidden in st.attributes:
    fg = bg
  var fs: FontStyles = {}
  if bold: fs.incl FontStyle.bold
  if taItalic in st.attributes: fs.incl FontStyle.italics
  let ul = if st.underlineColor.kind == tckDefault: fg else: resolveColor(st.underlineColor, fg)
  result = RunKey(fg: fg, bg: bg, ul: ul,
                  underline: (taUnderline in st.attributes or taDoubleUnderline in st.attributes),
                  strike: (taStrikethrough in st.attributes),
                  style: fs)

proc hasNonSpace(s: string): bool =
  for c in s:
    if c != ' ':
      return true
  false

proc paintRun(font: Font; area: coords.Rect; cw: float; ch, rowIdx, startCol, spanCols: int;
              key: RunKey; text: string; defaultBg: Color) =
  let x = colX(area, cw, startCol)
  let y = area.y + PadY + rowIdx * ch
  let w = colX(area, cw, startCol + spanCols) - x
  if key.bg != defaultBg:
    fillRect(rect(x, y, w, ch), key.bg)
  if key.underline:
    fillRect(rect(x, y + ch - 2, w, 1), key.ul)
  if key.strike:
    fillRect(rect(x, y + ch div 2, w, 1), key.ul)
  if hasNonSpace(text):
    discard drawText(styledFont(font, key.style), x, y, text, key.fg, TransBg)

proc toTermMods(mods: set[Modifier]): set[TerminexModifier] =
  if ShiftPressed in mods: result.incl tmShift
  if CtrlPressed in mods: result.incl tmControl
  if AltPressed in mods: result.incl tmAlt
  if GuiPressed in mods: result.incl tmSuper

proc mapUiKey(k: KeyCode): TerminexKey =
  case k
  of KeyA .. KeyZ:
    result = TerminexKey(ord(tkA) + ord(k) - ord(KeyA))
  of Key1: result = tk1
  of Key2: result = tk2
  of Key3: result = tk3
  of Key4: result = tk4
  of Key5: result = tk5
  of Key6: result = tk6
  of Key7: result = tk7
  of Key8: result = tk8
  of Key9: result = tk9
  of Key0: result = tk0
  of KeyF1 .. KeyF12:
    result = TerminexKey(ord(tkF1) + ord(k) - ord(KeyF1))
  of KeyEnter: result = tkEnter
  of KeySpace: result = tkSpace
  of KeyEsc: result = tkEscape
  of KeyTab: result = tkTab
  of KeyBackspace: result = tkBackspace
  of KeyDelete: result = tkDelete
  of KeyInsert: result = tkInsert
  of KeyLeft: result = tkArrowLeft
  of KeyRight: result = tkArrowRight
  of KeyUp: result = tkArrowUp
  of KeyDown: result = tkArrowDown
  of KeyPageUp: result = tkPageUp
  of KeyPageDown: result = tkPageDown
  of KeyHome: result = tkHome
  of KeyEnd: result = tkEnd
  of KeyComma: result = tkComma
  of KeyPeriod: result = tkDot
  of KeySlash: result = tkSlash
  of KeyMinus: result = tkMinus
  of KeyEqual, KeyPlus: result = tkEqual
  else: result = tkUnknown

proc handleKey*(v: var VTermView; e: Event): bool =
  if e.kind != KeyDownEvent:
    return false
  if GuiPressed in e.mods:
    case e.key
    of KeyC:
      if v.hasSelection():
        v.copySelection()
        return true
      return false
    of KeyV:
      v.paste()
      return true
    of KeyK:
      v.clearScrollback()
      return true
    else:
      return false

  if CtrlPressed in e.mods and AltPressed in e.mods:
    return false

  if v.session == nil or not v.session.running():
    if e.key == KeyEnter:
      v.restart(v.cwd)
      return true
    return true

  v.scrollOffset = 0
  v.hasSel = false
  let modes = v.session.screenInfo().modes

  if CtrlPressed in e.mods and ShiftPressed in e.mods and e.key == KeyC:
    v.copySelection()
    return true

  let special = e.key in {KeyEnter, KeyTab, KeyEsc, KeyBackspace, KeyDelete,
                          KeyInsert, KeyLeft, KeyRight, KeyUp, KeyDown,
                          KeyPageUp, KeyPageDown, KeyHome, KeyEnd,
                          KeyF1 .. KeyF12}
  if special or CtrlPressed in e.mods:
    let ev = TerminexKeyEvent(key: mapUiKey(e.key), text: "",
                              modifiers: toTermMods(e.mods))
    v.writeSession(terminalKeyInput(ev, modes))
    return true
  true

proc termMouseButton(b: MouseButton): TerminexMouseButton =
  case b
  of LeftButton: tmbPrimary
  of MiddleButton: tmbMiddle
  of RightButton: tmbSecondary

proc handleInput*(v: var VTermView; e: Event; area: coords.Rect; focused: bool;
                  cwd = ""): bool =
  v.lastArea = area
  if cwd.len > 0:
    v.cwd = cwd
  let (cw, ch) = cellMetrics(v.font)
  v.cwExact = cw
  v.cellH = ch

  let wantsSpawn = e.kind == TextInputEvent or e.kind == MouseDownEvent or
    (e.kind == KeyDownEvent and GuiPressed notin e.mods and
     not (CtrlPressed in e.mods and AltPressed in e.mods))
  if wantsSpawn and v.session == nil:
    v.spawnSession(area, v.cwd)

  if v.session != nil:
    let (cols, rows) = gridSize(area, cw, ch)
    let info = v.session.screenInfo()
    if info.columns != cols or info.rows != rows:
      v.session.resize(cols, rows)

  case e.kind
  of KeyDownEvent:
    if not focused: return false
    return v.handleKey(e)
  of TextInputEvent:
    if not focused: return false
    if v.session != nil and v.session.running():
      var text = ""
      for i in 0..3:
        if e.text[i] != '\0': text.add e.text[i]
      if AltPressed in e.mods and text.len == 1:
        text = "\x1b" & text
      if text.len > 0:
        v.scrollOffset = 0
        v.hasSel = false
        v.writeSession(text)
      return true
    return false
  of MouseWheelEvent:
    if v.session == nil: return false
    let info = v.session.screenInfo()
    let lines = wheelLines(e)
    if lines == 0: return true
    if info.modes.mouseTracking != tmtNone and ShiftPressed notin e.mods and v.session.running():
      let btn = if lines > 0: tmbWheelUp else: tmbWheelDown
      let row = clamp((e.y - area.y - PadY) div ch, 0, max(0, info.rows - 1))
      let col = clamp(int(float(e.x - area.x - PadX) / cw), 0, max(0, info.columns - 1))
      let n = min(abs(lines), 5)
      for i in 0 ..< n:
        v.writeSession(encodeTerminalMouseInput(info.modes, info.columns, info.rows,
          row, col, btn, toTermMods(e.mods)))
      return true
    if info.alternateScreen:
      if info.modes.alternateScroll and v.session.running():
        let keyEv = if lines > 0:
          TerminexKeyEvent(key: tkArrowUp, modifiers: {})
        else:
          TerminexKeyEvent(key: tkArrowDown, modifiers: {})
        let seqBytes = terminalKeyInput(keyEv, info.modes)
        for i in 0 ..< min(abs(lines), 20):
          v.writeSession(seqBytes)
      return true
    v.scrollOffset = clamp(v.scrollOffset + lines, 0, info.scrollbackCount)
    return true
  of MouseDownEvent:
    if v.session == nil: return false
    let info = v.session.screenInfo()
    let row = clamp((e.y - area.y - PadY) div ch, 0, max(0, info.rows - 1))
    let col = clamp(int(float(e.x - area.x - PadX) / cw), 0, max(0, info.columns - 1))
    if info.modes.mouseTracking != tmtNone and ShiftPressed notin e.mods and v.session.running():
      if e.button == LeftButton or e.button == MiddleButton or e.button == RightButton:
        v.trackingDown = true
        v.trackingBtn = termMouseButton(e.button)
        v.writeSession(encodeTerminalMouseInput(info.modes, info.columns, info.rows,
          row, col, v.trackingBtn, toTermMods(e.mods)))
      return true
    if e.button == LeftButton:
      let absLine = max(0, info.totalLineCount - info.rows - v.scrollOffset) + row
      v.selecting = true
      v.hasSel = true
      v.selAnchorAbs = absLine
      v.selAnchorCol = col
      v.selCaretAbs = absLine
      v.selCaretCol = col
      return true
    return true
  of MouseMoveEvent:
    if v.session == nil: return false
    let info = v.session.screenInfo()
    let row = clamp((e.y - area.y - PadY) div ch, 0, max(0, info.rows - 1))
    let col = clamp(int(float(e.x - area.x - PadX) / cw), 0, max(0, info.columns - 1))
    if v.trackingDown:
      if info.modes.mouseTracking != tmtNone and v.session.running():
        v.writeSession(encodeTerminalMouseInput(info.modes, info.columns, info.rows,
          row, col, v.trackingBtn, toTermMods(e.mods), motion = true))
      return true
    if v.selecting:
      v.selCaretAbs = max(0, info.totalLineCount - info.rows - v.scrollOffset) + row
      v.selCaretCol = col
      return true
    return false
  of MouseUpEvent:
    if v.session == nil: return false
    let info = v.session.screenInfo()
    let row = clamp((e.y - area.y - PadY) div ch, 0, max(0, info.rows - 1))
    let col = clamp(int(float(e.x - area.x - PadX) / cw), 0, max(0, info.columns - 1))
    if v.trackingDown:
      v.trackingDown = false
      if v.session.running():
        v.writeSession(encodeTerminalMouseInput(info.modes, info.columns, info.rows,
          row, col, v.trackingBtn, toTermMods(e.mods), release = true))
      return true
    if v.selecting and e.button == LeftButton:
      v.selCaretAbs = max(0, info.totalLineCount - info.rows - v.scrollOffset) + row
      v.selCaretCol = col
      v.selecting = false
      if not v.hasSelection():
        v.hasSel = false
      elif v.copyOnSelect:
        v.copySelection()
      return true
    return false
  else:
    return false

proc render*(v: var VTermView; area: coords.Rect; focused: bool; cwd = "") =
  v.lastArea = area
  if cwd.len > 0:
    v.cwd = cwd
  let (cw, ch) = cellMetrics(v.font)
  v.cwExact = cw
  v.cellH = ch
  v.ensureStarted(area, v.cwd)

  let defaultBg = currentTheme.getColor(tcBackground)
  let defaultFg = currentTheme.getColor(tcText)
  fillRect(area, defaultBg)

  if v.session != nil:
    let (cols, rows) = gridSize(area, cw, ch)
    let info = v.session.screenInfo()
    if info.columns != cols or info.rows != rows:
      v.session.resize(cols, rows)
    discard v.poll()

  saveState()
  setClipRect(area)

  if v.session == nil:
    if v.failed.len > 0:
      discard drawText(v.font, area.x + PadX, area.y + PadY, "Failed to start shell: " & v.failed,
                       currentTheme.getColor(tcError), TransBg)
      discard drawText(v.font, area.x + PadX, area.y + PadY + ch,
                       "Press Enter to retry.", defaultFg, TransBg)
  else:
    let info = v.session.screenInfo()
    let (cols, rows) = gridSize(area, cw, ch)
    let sbCount = info.scrollbackCount
    let total = info.totalLineCount
    v.scrollOffset = clamp(v.scrollOffset, 0, sbCount)
    let firstAbs = total - info.rows - v.scrollOffset
    let selOn = v.hasSelection()
    let (l1, c1, l2, c2) = v.normSelection()
    let screenRef = v.session.screen

    template cellAtCol(col: int, absIdx: int, screenRow: int, sbLine: TerminexLine,
                       isHist: bool): TerminexCell =
      if isHist:
        (if col >= 0 and col < sbLine.len: sbLine[col] else: TerminexCell(text: ""))
      else:
        screenRef.cellAt(screenRow, col)

    for r in 0 ..< rows:
      let absIdx = firstAbs + r
      if absIdx < 0 or absIdx >= total: continue
      let isHist = absIdx < sbCount
      var sbLine: TerminexLine = @[]
      if isHist:
        sbLine = v.session.lineAtAbsolute(absIdx)
      let screenRow = absIdx - sbCount

      var runOn = false
      var runStart = 0
      var runKey: RunKey
      var runText = ""

      template flushRun(endCol: int) =
        if runOn and endCol > runStart:
          paintRun(v.font, area, cw, ch, r, runStart, endCol - runStart,
                   runKey, runText, defaultBg)
          runOn = false
          runText.setLen(0)

      var c = 0
      while c < cols:
        let cell = cellAtCol(c, absIdx, screenRow, sbLine, isHist)
        var span = 1
        if c + 1 < cols and not cell.continuation and
           cellAtCol(c + 1, absIdx, screenRow, sbLine, isHist).continuation:
          span = 2

        let selected = selOn and (absIdx, c) >= (l1, c1) and (absIdx, c) < (l2, c2)
        let key = resolvedStyle(cell.style, defaultFg, defaultBg, selected)
        let txt = if cell.continuation or cell.text.len == 0: " " else: cell.text

        if span > 1 or txt.len > 1:
          flushRun(c)
          paintRun(v.font, area, cw, ch, r, c, span, key, txt, defaultBg)
        else:
          if runOn and key != runKey:
            flushRun(c)
          if not runOn:
            runOn = true
            runStart = c
            runKey = key
            runText.setLen(0)
          runText.add txt[0]
        c += span
      flushRun(cols)

    if v.scrollOffset == 0 and info.cursor.visible and
       info.cursor.position.row in 0 ..< info.rows and
       info.cursor.position.column in 0 ..< info.columns:
      let cr = info.cursor.position.row
      let cc = info.cursor.position.column
      let cx = colX(area, cw, cc)
      let colW = colX(area, cw, cc + 1) - cx
      let cy = area.y + PadY + cr * ch
      let cursorColor = currentTheme.getColor(tcCursor)
      if focused:
        case info.cursor.shape
        of tcsBlock:
          fillRect(rect(cx, cy, colW, ch), cursorColor)
          let cell = screenRef.cellAt(cr, cc)
          if not cell.continuation and cell.text.len > 0:
            let st = resolvedStyle(cell.style, defaultFg, defaultBg, false)
            discard drawText(styledFont(v.font, st.style), cx, cy, cell.text, defaultBg, TransBg)
        of tcsUnderline:
          fillRect(rect(cx, cy + ch - 2, colW, 2), cursorColor)
        of tcsBar:
          fillRect(rect(cx, cy, 2, ch), cursorColor)
      else:
        drawFrame(rect(cx, cy, colW, ch), cursorColor, 1)

    if v.session.state() == tssExited:
      let bh = ch + 4
      let by = area.y + area.h - bh
      fillRect(rect(area.x, by, area.w, bh), currentTheme.getColor(tcSurface))
      discard drawText(v.font, area.x + PadX, by + 2,
        "Shell exited (code " & $v.session.exitCode() & "). Press Enter to restart.",
        currentTheme.getColor(tcTextSecondary), TransBg)
    elif v.scrollOffset > 0:
      discard drawText(v.font, area.x + max(PadX, area.w - 120), area.y + PadY,
        "[scroll " & $v.scrollOffset & "]", currentTheme.getColor(tcTextSecondary), TransBg)

  restoreState()
