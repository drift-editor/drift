## Status-bar rendering, LSP/DAP status strings, clickable section bounds.

proc lspStatusString(app: App): string =
  if app.lspServer.len > 0:
    return "LSP: " & app.lspServer
  if app.lspStarting:
    return "LSP: starting..."
  return "LSP: off"

proc lspStatusColor(app: App): screen.Color =
  ## Green when the server is ready, yellow while starting/off/error.
  if app.lspThread != nil and app.lspThread.isReady.load(moAcquire):
    return currentTheme.getColor(tcSuccess)
  currentTheme.getColor(tcWarning)


proc dapStatusString(app: App): string =
  case app.debugState
  of dssOff: "DBG: off"
  of dssStarting: "DBG: starting..."
  of dssReady: "DBG: ready"
  of dssRunning: "DBG: running"
  of dssStopped: "DBG: stopped"
  of dssError: "DBG: error"
  of dssTerminated: "DBG: terminated"


proc updateStatus(app: App) =
  var leftSections: seq[string]
  var rightSections: seq[string]
  var lspIdx = -1
  var dapIdx = -1
  var aiIdx = -1
  var terminalIdx = -1
  var currLine = 0
  var currCol = 0
  let branch = app.gitPanel.currentBranch
  let branchLabel = if branch.len > 0:
    branch & (if app.gitPanel.isDirty: " *" else: "")
  else: ""
  app.statusBar.lspStatusColor = app.lspStatusColor()

  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    leftSections = if branchLabel.len > 0:
      @[branchLabel, "No file"]
    else:
      @["No file"]
    rightSections = @[app.lspStatusString(), app.dapStatusString(), "AI", ""]
    lspIdx = 0
    dapIdx = 1
    aiIdx = 2
    terminalIdx = 3
  else:
    let b = app.buffers[app.currentBuffer]
    let name = if b.mdPreview != nil: "Preview: " & b.mdPreview.sourceTitle
               elif b.path.len > 0: b.path.extractFilename
               else: "untitled"
    if b.isImage:
      leftSections = @[name]
      rightSections = @[
        $b.imageWidth & " x " & $b.imageHeight,
        app.lspStatusString(),
        app.dapStatusString(),
        "AI",
        ""
      ]
      lspIdx = 1
      dapIdx = 2
      aiIdx = 3
      terminalIdx = 4
    elif b.mdPreview != nil:
      leftSections = @[name]
      rightSections = @["Markdown Preview", app.lspStatusString(), app.dapStatusString(), "AI", ""]
      lspIdx = 1
      dapIdx = 2
      aiIdx = 3
      terminalIdx = 4
      app.statusBar.lineEndingIndex = -1
      app.statusBar.encodingIndex = -1
    elif b.diffPath.len > 0:
      leftSections = @[name]
      rightSections = @["Diff", app.lspStatusString(), app.dapStatusString(), "AI", ""]
      lspIdx = 1
      dapIdx = 2
      aiIdx = 3
      terminalIdx = 4
      app.statusBar.lineEndingIndex = -1
      app.statusBar.encodingIndex = -1
    else:
      let modified = if b.ed.changed: " *" else: ""
      let lineEnding = b.ed.eolName
      let lang = langToString(b.ed.lang)
      currLine = b.ed.currentLine
      currCol = b.ed.currentCol
      leftSections = if branchLabel.len > 0:
        @[branchLabel, name & modified]
      else:
        @[name & modified]
      rightSections = @[
        "Ln " & $(currLine + 1) & ", Col " & $(currCol + 1),
        b.ed.encoding,
        lineEnding,
        lang,
        app.lspStatusString(),
        app.dapStatusString(),
        "AI",
        ""
      ]
      lspIdx = 4
      dapIdx = 5
      aiIdx = 6
      terminalIdx = 7
      app.statusBar.encodingIndex = 1
      app.statusBar.lineEndingIndex = 2

  var remoteIdx = -1
  if terminalIdx >= 0:
    rightSections.insert("", terminalIdx)
    remoteIdx = terminalIdx
    terminalIdx += 1

  var rightTextParts: seq[string]
  for s in rightSections:
    if s.len > 0:
      rightTextParts.add(s)
  let statusText = leftSections.join(" | ") & " :: " & rightTextParts.join(" | ")
  if statusText != app.lastStatusText or currLine != app.lastCurrentLine or currCol != app.lastCurrentCol:
    app.statusBar.leftSections = leftSections
    app.statusBar.rightSections = rightSections
    app.statusBar.leftIcons = if leftSections.len > 0 and app.gitPanel.currentBranch.len > 0:
      @[iiGitBranch] & newSeq[IconId](leftSections.len - 1)
    else:
      newSeq[IconId](leftSections.len)
    app.statusBar.rightIcons = newSeq[IconId](rightSections.len)
    app.statusBar.rightCompact = newSeq[bool](rightSections.len)
    if aiIdx >= 0:
      app.statusBar.rightIcons[aiIdx] = iiSparkle
    if terminalIdx >= 0:
      app.statusBar.rightIcons[terminalIdx] = iiTerminal
      app.statusBar.rightCompact[terminalIdx] = true
    if remoteIdx >= 0:
      app.statusBar.rightIcons[remoteIdx] = iiDeviceMobile
      app.statusBar.rightCompact[remoteIdx] = true
      app.statusBar.remoteIndex = remoteIdx
    app.statusBar.rightColors = @[]
    for _ in 0 ..< rightSections.len:
      app.statusBar.rightColors.add(color(0, 0, 0, 0))
    app.statusBar.activeRightIndex = -1
    app.statusBar.lspIndex = lspIdx
    app.statusBar.dapIndex = dapIdx
    app.statusBar.aiIndex = aiIdx
    app.statusBar.terminalIndex = terminalIdx
    app.lastStatusText = statusText
    app.lastCurrentLine = currLine
    app.lastCurrentCol = currCol

  app.statusBar.remoteStatusColor =
    if app.remoteServer != nil and app.remoteServer.isRunning():
      currentTheme.getColor(tcSuccess)
    else:
      color(0, 0, 0, 0)

  # Diagnostic summary section (always updated since counts change independently)
  let (errCount, warnCount, infoCount, hintCount) = app.diagPanel.store.severityCounts()
  let baseLen = leftSections.len

  # Always show: [iiError] N  [iiWarning] N  [iiInfo] N  [iiHint] N
  app.statusBar.leftSections.setLen(baseLen)
  app.statusBar.leftIcons.setLen(baseLen)
  app.statusBar.leftColors.setLen(baseLen)

  let errColor = if errCount > 0: currentTheme.getColor(tcError) else: currentTheme.getColor(tcText)
  let warnColor = if warnCount > 0: currentTheme.getColor(tcWarning) else: currentTheme.getColor(tcText)
  let infoColor = if infoCount > 0: currentTheme.getColor(tcInfo) else: currentTheme.getColor(tcText)
  let hintColor = if hintCount > 0: currentTheme.getColor(tcTextSecondary) else: currentTheme.getColor(tcText)

  app.statusBar.leftSections.add($errCount)
  app.statusBar.leftIcons.add(iiError)
  app.statusBar.leftColors.add(errColor)

  app.statusBar.leftSections.add($warnCount)
  app.statusBar.leftIcons.add(iiWarning)
  app.statusBar.leftColors.add(warnColor)

  app.statusBar.leftSections.add($infoCount)
  app.statusBar.leftIcons.add(iiInfo)
  app.statusBar.leftColors.add(infoColor)

  app.statusBar.leftSections.add($hintCount)
  app.statusBar.leftIcons.add(iiHint)
  app.statusBar.leftColors.add(hintColor)



proc rightSectionIndexAt(app: App, statusBounds: coords.Rect, px, py: int): int =
  ## Returns the index of the right status bar section at (px, py), or -1.
  if not statusBounds.contains(point(px, py)): return -1
  let font = app.statusFont
  var rightWidth = 0
  var sectionWidths: seq[int]
  for i in 0 ..< app.statusBar.rightSections.len:
    let sectionW = app.statusBar.rightSectionWidth(font, i)
    sectionWidths.add(sectionW)
    rightWidth += sectionW
  var x = statusBounds.x + statusBounds.w - rightWidth
  for i, w in sectionWidths:
    if px >= x and px < x + w:
      return i
    x += w
  return -1


proc sectionBoundsAtIndex(app: App, statusBounds: coords.Rect, idx: int): coords.Rect =
  ## Compute the bounds of the right status bar section at the given index.
  if idx < 0 or idx >= app.statusBar.rightSections.len:
    return rect(0, 0, 0, 0)
  let font = app.statusFont
  var rightWidth = 0
  for i in 0 ..< app.statusBar.rightSections.len:
    rightWidth += app.statusBar.rightSectionWidth(font, i)
  var x = statusBounds.x + statusBounds.w - rightWidth
  for i in 0 ..< app.statusBar.rightSections.len:
    let w = app.statusBar.rightSectionWidth(font, i)
    if i == idx:
      return rect(x, statusBounds.y, w, statusBounds.h)
    x += w


proc aiSectionBounds(app: App, statusBounds: coords.Rect): coords.Rect =
  sectionBoundsAtIndex(app, statusBounds, app.statusBar.aiIndex)


proc terminalSectionBounds(app: App, statusBounds: coords.Rect): coords.Rect =
  sectionBoundsAtIndex(app, statusBounds, app.statusBar.terminalIndex)

proc remoteSectionBounds(app: App, statusBounds: coords.Rect): coords.Rect =
  sectionBoundsAtIndex(app, statusBounds, app.statusBar.remoteIndex)


proc pushClipboardHistory*(app: App, text: string) =
  ## Add text to the clipboard ring, removing duplicates and capping at config size.
  if text.len == 0 or app.config.clipboardHistorySize <= 0:
    return
  let idx = app.clipboardHistory.find(text)
  if idx >= 0:
    app.clipboardHistory.delete(idx)
  app.clipboardHistory.insert(text, 0)
  if app.clipboardHistory.len > app.config.clipboardHistorySize:
    app.clipboardHistory.setLen(app.config.clipboardHistorySize)


proc lspSectionBounds(app: App, statusBounds: coords.Rect): coords.Rect =
  sectionBoundsAtIndex(app, statusBounds, app.statusBar.lspIndex)


proc branchSectionBounds(app: App, statusBounds: coords.Rect): coords.Rect =
  if app.statusBar.leftSections.len < 2: return rect(0, 0, 0, 0)
  let font = app.statusFont
  let ext = font.measureText(app.statusBar.leftSections[0])
  let iconW = 16 + 4  # icon + gap
  let w = iconW + ext.w + SectionPadding * 2
  return rect(statusBounds.x + SectionPadding, statusBounds.y, w, statusBounds.h)


proc diagSectionBounds(app: App, statusBounds: coords.Rect): coords.Rect =
  ## Returns the bounds covering the diagnostic (error/warning/info/hint) left sections.
  if app.statusBar.leftSections.len == 0: return rect(0, 0, 0, 0)
  let font = app.statusFont
  var diagStart = -1
  for i, icon in app.statusBar.leftIcons:
    if i >= app.statusBar.leftSections.len: break
    if icon in {iiError, iiWarning, iiInfo, iiHint}:
      diagStart = i
      break
  if diagStart < 0: return rect(0, 0, 0, 0)
  var x = statusBounds.x + SectionPadding
  for i in 0 ..< diagStart:
    let iconW = if i < app.statusBar.leftIcons.len and app.statusBar.leftIcons[i] != iiNone: 16 + 4 else: 0
    x += iconW + font.measureText(app.statusBar.leftSections[i]).w + SectionPadding * 2
  var totalW = 0
  for i in diagStart ..< app.statusBar.leftSections.len:
    let icon = if i < app.statusBar.leftIcons.len: app.statusBar.leftIcons[i] else: iiNone
    let iconW = if icon != iiNone: 16 + 4 else: 0
    totalW += iconW + font.measureText(app.statusBar.leftSections[i]).w + SectionPadding * 2
  return rect(x, statusBounds.y, totalW, statusBounds.h)


proc updateTitle(app: App) =
  if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
    let b = app.buffers[app.currentBuffer]
    let name = if b.mdPreview != nil: "Preview: " & b.mdPreview.sourceTitle
               elif b.path.len > 0: b.path.extractFilename
               else: "untitled"
    let prefix = if b.mdPreview == nil and b.ed.changed: "• " else: ""
    setWindowTitle(prefix & name & " - Drift")
  else:
    setWindowTitle("Drift")

