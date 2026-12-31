## Terminal sessions (F22) and the Terminal tab's ⋯ menu.
## Included into app.nim; `app.term` is the active session (template there).
## Sessions are full PTY shells (VTermView backed by terminex).

proc termInitialCwd(app: App): string =
  if app.fileExplorer != nil and app.fileExplorer.rootPath.len > 0:
    return app.fileExplorer.rootPath
  getCurrentDir()

proc newTermSession*(app: App): int =
  ## Create a PTY shell session, make it active and show the terminal panel.
  var t = createVTermView(app.termFont)
  t.cwd = termInitialCwd(app)
  app.terms.add t
  app.termNums.add app.nextTermNum
  inc app.nextTermNum
  app.activeTerm = app.terms.len - 1
  app.showTerminal = true
  app.bottomPanelTab = "terminal"
  app.focus = afTerminal
  result = app.activeTerm

proc switchTermSession*(app: App; idx: int) =
  if idx >= 0 and idx < app.terms.len:
    if idx != app.activeTerm and app.terms.len > 0 and app.activeTerm >= 0 and
       app.activeTerm < app.terms.len:
      app.terms[app.activeTerm].cancelPointerInteraction()
    app.activeTerm = idx
    app.bottomPanelTab = "terminal"
    app.focus = afTerminal

proc closeTermSession*(app: App; idx: int) =
  ## Kill the session's shell and drop it. Closing the last session also
  ## closes the terminal panel; a fresh lazy session is kept so `app.term`
  ## stays valid and the next open starts clean.
  if idx < 0 or idx >= app.terms.len: return
  let wasActive = idx == app.activeTerm
  let curCwd = app.term.cwd
  app.terms[idx].shutdown()
  app.terms.delete(idx)
  app.termNums.delete(idx)
  if app.terms.len == 0:
    var fresh = createVTermView(app.termFont)
    fresh.cwd = if curCwd.len > 0: curCwd else: termInitialCwd(app)
    app.terms.add fresh
    app.activeTerm = 0
    app.termNums = @[1]
    app.nextTermNum = 2
    app.showTerminal = false
    if app.focus == afTerminal: app.focus = afEditor
  elif wasActive:
    app.activeTerm = min(idx, app.terms.len - 1)
  elif idx < app.activeTerm:
    dec app.activeTerm

proc terminalCopySelection*(app: App) =
  if app.terms.len == 0: return
  let sel = app.term.selectedText()
  if sel.len > 0:
    putClipboardText(sel)
    app.pushClipboardHistory(sel)

proc terminalClear*(app: App) =
  if app.terms.len > 0:
    app.term.clearTerminal()

proc toggleTermCopyOnSelect*(app: App) =
  app.config.terminalCopyOnSelect = not app.config.terminalCopyOnSelect
  app.saveAppConfig()

type
  BottomTabStrip* = object
    problemsRect*: coords.Rect
    termRect*: coords.Rect        ## Terminal tab itself == session 0
    dotsRect*: coords.Rect        ## ⋯ menu at right edge of Terminal tab
    debugRect*: coords.Rect
    extraSessionRects*: seq[coords.Rect]  ## terms[1..], placed after Debug

proc bottomTabStrip*(app: App; hdr: coords.Rect): BottomTabStrip =
  ## Bottom tab bar geometry: Problems, Terminal (session 0, with ⋯), Debug at
  ## fixed positions, then extra terminal sessions after Debug. Shared by
  ## render and hit testing so clicks always match what is drawn.
  result.problemsRect = rect(hdr.x, hdr.y, BottomTabWidth, hdr.h)
  result.termRect = rect(hdr.x + BottomTabWidth, hdr.y, BottomTabWidth, hdr.h)
  result.dotsRect = rect(hdr.x + BottomTabWidth * 2 - TermDotsWidth, hdr.y,
                         TermDotsWidth, hdr.h)
  result.debugRect = rect(hdr.x + BottomTabWidth * 2, hdr.y, BottomTabWidth, hdr.h)
  var x = hdr.x + BottomTabWidth * 3
  let maxEnd = hdr.x + hdr.w - 30
  for i in 1 ..< app.terms.len:
    if x + BottomTabWidth > maxEnd: break
    result.extraSessionRects.add(rect(x, hdr.y, BottomTabWidth, hdr.h))
    x += BottomTabWidth

proc showTerminalMenu*(app: App; x, y: int) =
  ## The ⋯ on the Terminal tab: session and selection actions.
  if app.terms.len == 0: return
  let hasSel = app.term.hasSelection()
  app.contextMenu.clear()
  app.contextMenu.addItem("terminal.new", "New Terminal",
    proc() = discard app.newTermSession(), "Ctrl+Alt+T")
  app.contextMenu.addItem("terminal.close", "Close Terminal",
    proc() = app.closeTermSession(app.activeTerm))
  app.contextMenu.addSeparator()
  app.contextMenu.addItem("terminal.copy", "Copy",
    proc() = app.terminalCopySelection(), "Cmd+C", hasSel)
  app.contextMenu.addItem("terminal.clear", "Clear",
    proc() = app.terminalClear())
  app.contextMenu.addSeparator()
  app.contextMenu.addCheckbox("terminal.copyOnSelect", "Copy on Select",
    app.config.terminalCopyOnSelect,
    proc() = app.toggleTermCopyOnSelect())
  app.contextMenu.showAt(x, y, app.width, app.height)
