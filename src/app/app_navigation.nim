## Cross-file navigation history wiring (issue #39).
##
## Recording happens at three kinds of sites:
## - `switchBuffer` records the departure (forced) and the arrival
##   (provisional, so an immediately following gotoLine refines it).
## - `gotoLineNav` wraps semantic jumps (definition, references, search
##   results, diagnostics, outline, go-to-line) and records the arrival.
## - `pollNavigationHistory` runs once per frame and records large manual
##   cursor movements (>= NavPollLineThreshold lines) or file changes that
##   no explicit hook saw.
## Restoring a back/forward entry suppresses recording via `navRestoring`.

const NavPollLineThreshold = 10

proc navCapture(app: App): Option[NavLocation] =
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return none(NavLocation)
  let b = app.buffers[app.currentBuffer]
  if b.path.len == 0 or b.isImage or b.diffPath.len > 0 or b.mdPreview != nil:
    return none(NavLocation)
  some(NavLocation(path: b.path, line: b.ed.currentLine, col: b.ed.currentCol,
                   firstLine: b.ed.firstLine.int))

proc navRecord(app: App; force = false; provisional = false) =
  if app.navRestoring or app.navHistory == nil:
    return
  let loc = app.navCapture()
  if loc.isSome:
    app.navHistory.record(loc.get(), force, provisional)

proc gotoLineNav(app: App; idx: int; line, col: int) =
  ## gotoLine plus an arrival record. The record merges into a provisional
  ## entry when the buffer was just opened, so open+jump is one history step.
  if idx < 0 or idx >= app.buffers.len:
    return
  app.buffers[idx].ed.gotoLine(line, col)
  app.navRecord(force = true)

proc gotoLineBytesNav(app: App; idx: int; line, byteCol: int) =
  ## 1-based `line` and 0-based byte `byteCol` jump plus arrival record.
  if idx < 0 or idx >= app.buffers.len:
    return
  app.buffers[idx].ed.gotoLineBytes(line, byteCol)
  app.navRecord(force = true)

proc navRestore(app: App; loc: NavLocation) =
  app.navRestoring = true
  defer: app.navRestoring = false
  let idx = app.openBuffer(loc.path)
  if idx < 0:
    return
  if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
    app.buffers[app.currentBuffer].ed.gotoLine(loc.line + 1, loc.col)
    app.buffers[app.currentBuffer].ed.scrollTo(loc.firstLine)
    app.updateStatus()

proc navGoBack*(app: App) =
  if app.navHistory == nil:
    return
  let loc = app.navHistory.back()
  if loc.isSome:
    app.navRestore(loc.get())

proc navGoForward*(app: App) =
  if app.navHistory == nil:
    return
  let loc = app.navHistory.forward()
  if loc.isSome:
    app.navRestore(loc.get())

proc pollNavigationHistory(app: App) =
  if app.navHistory == nil:
    return
  let loc = app.navCapture()
  if loc.isNone:
    app.navHasPoll = false
    return
  let l = loc.get()
  if app.navRestoring:
    app.navLastPoll = l
    app.navHasPoll = true
    return
  if app.navHasPoll:
    let p = app.navLastPoll
    if l.path != p.path or abs(l.line - p.line) >= NavPollLineThreshold:
      app.navHistory.record(l)
  app.navLastPoll = l
  app.navHasPoll = true