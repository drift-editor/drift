## Document model: buffers, files, diff view, recent files, breakpoints.

# Forward declarations (bodies defined below or in other included files) so
# earlier procs can call them.
proc updateBreakpointMarkers(app: App; idx: int)
proc loadDiffContent(app: App; path: string; staged: bool)
proc lspExeFor(serverName: string): string
proc saveBuffer(app: App, idx: int; silent: bool = false): bool
proc addAppBuffer(app: App; buffer: Buffer): int
proc cloneBufferIntoPane(app: App; sourceIdx, paneId: int): int
proc rebuildPaneTabs(app: App; paneId: int)
proc updateBufferTab(app: App; idx: int)
proc focusPane(app: App; paneId: int)
proc bufferIndexById(app: App; bufferId: int): int
proc paneIdForBuffer(app: App; bufferId: int): int
proc activePaneNode(app: App): EditorPaneNode
proc ensurePaneTabBar(app: App; paneId: int): TabBar
proc syncDocumentViews(app: App)
proc navRecord(app: App; force = false; provisional = false)

proc showWelcome*(app: App) =
  app.screen = asWelcome
  app.welcomeScreen.show()


proc hideWelcome*(app: App) =
  app.screen = asWorkspace
  app.welcomeScreen.hide()


proc switchBuffer(app: App, idx: int) =
  if idx >= 0 and idx < app.buffers.len:
    app.navRecord(force = true)
    app.comp.dismiss()
    let bufferId = app.buffers[idx].id
    let ownerPaneId = app.paneIdForBuffer(bufferId)
    if ownerPaneId >= 0 and ownerPaneId != app.activePaneId:
      app.focusPane(ownerPaneId)
    let node = app.activePaneNode()
    if node != nil:
      node.pane.addBuffer(bufferId)
      app.tabBar = app.ensurePaneTabBar(node.pane.id)
    app.currentBuffer = idx
    app.diffView = app.buffers[idx].diffView
    app.updateStatus()
    app.updateTitle()
    app.updateBreakpointMarkers(idx)
    discard app.tabBar.setActiveTab($bufferId)
    if app.screen == asWelcome:
      app.hideWelcome()
    let b = app.buffers[idx]
    if b.diffPath.len > 0:
      app.loadDiffContent(b.diffPath, b.diffStaged)
    if app.searchPanel.inline:
      if b.isImage or b.diffPath.len > 0 or b.mdPreview != nil:
        app.searchPanel.hide(nil)
        app.focus = afEditor
      else:
        app.searchPanel.findAll(addr app.buffers[idx].ed)
    app.navRecord(force = true, provisional = true)


proc closeBuffer(app: App, idx: int; closeEmptyPane = true) =
  if idx < 0 or idx >= app.buffers.len:
    return
  app.navRecord(force = true)
  app.comp.dismiss()
  let b = app.buffers[idx]
  let bufferId = b.id
  let closedPath = b.path
  let ownerPaneId = app.paneIdForBuffer(bufferId)
  let previousActiveBufferId = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
    app.buffers[app.currentBuffer].id
  else:
    -1
  if b.path.len > 0 and app.config.closedTabHistorySize > 0:
    app.closedTabs.add(ClosedTabInfo(path: b.path, line: b.ed.currentLine, col: b.ed.currentCol))
    if app.closedTabs.len > app.config.closedTabHistorySize:
      app.closedTabs.delete(0)

  var paneClosed = false
  var focusTarget = -1
  if ownerPaneId >= 0:
    let owner = app.editorTree.findPaneNode(ownerPaneId)
    if owner != nil:
      discard owner.pane.removeBuffer(bufferId)
      if closeEmptyPane and owner.pane.bufferIds.len == 0 and
         app.editorTree.paneIds().len > 1:
        paneClosed = true
        if ownerPaneId == app.activePaneId:
          let nextId = app.editorTree.nextPaneId(ownerPaneId)
          if nextId != ownerPaneId:
            focusTarget = nextId

  var otherViewExists = false
  for i, other in app.buffers:
    if i != idx and other.path == closedPath:
      otherViewExists = true
      break
  if closedPath.len > 0 and not otherViewExists and
     app.lspThread != nil and app.lspThread.isReady.load(moAcquire):
    app.lspThread.notifyDidClose(closedPath)

  app.buffers.delete(idx)
  app.bufferMarkers.delete(idx)
  app.lastColorScanCacheIds.delete(idx)
  app.lastDiagLines.delete(idx)
  app.lastDiffLines.delete(idx)
  app.bufferLines.delete(idx)
  app.lastBracketBuffer = -1
  if paneClosed:
    var newTree = app.editorTree
    discard newTree.removePane(ownerPaneId)
    app.editorTree = newTree
    app.paneTabBars.del(ownerPaneId)
  elif ownerPaneId >= 0:
    app.rebuildPaneTabs(ownerPaneId)

  if paneClosed:
    if focusTarget >= 0:
      app.focusPane(focusTarget)
    else:
      let activeId = previousActiveBufferId
      app.currentBuffer = app.bufferIndexById(activeId)
      if app.currentBuffer >= 0:
        app.switchBuffer(app.currentBuffer)
      else:
        app.focusPane(app.activePaneId)
        if app.searchPanel.inline:
          app.searchPanel.hide(nil)
          app.focus = afEditor
  else:
    let activeId = if ownerPaneId == app.activePaneId:
      let owner = app.editorTree.findPaneNode(ownerPaneId)
      if owner == nil: -1 else: owner.pane.activeBufferId
    else:
      previousActiveBufferId
    app.currentBuffer = app.bufferIndexById(activeId)
    if app.currentBuffer >= 0:
      app.switchBuffer(app.currentBuffer)
    else:
      app.focusPane(app.activePaneId)
      if app.searchPanel.inline:
        app.searchPanel.hide(nil)
        app.focus = afEditor


proc showDiffView*(app: App; path: string; staged: bool = false) =
  ## Open a split diff view as a new tab.
  let repoRoot = if app.gitPanel.currentPath.len > 0: app.gitPanel.currentPath else: getCurrentDir()
  if not gitcmd.isGitRepository(repoRoot):
    discard app.notificationManager.warning("Not a git repository")
    return
  let active = app.activePaneNode()
  if active != nil:
    for bufferId in active.pane.bufferIds:
      let i = app.bufferIndexById(bufferId)
      if i >= 0 and app.buffers[i].diffPath == path and app.buffers[i].diffStaged == staged:
        app.switchBuffer(i)
        return
  var ed = createSynEdit(app.font, app.editorTheme())
  let idx = app.addAppBuffer(Buffer(
    documentId: -1, ed: ed, path: path, readOnly: true,
    diffPath: path, diffStaged: staged))
  app.switchBuffer(idx)
  app.loadDiffContent(path, staged)
  if app.tooltip.visible: app.tooltip.hideTooltip()


proc hideDiffView*(app: App) =
  discard


proc addRecentFile(app: App, path: string) =
  app.recentFiles = addToRecentFiles(app.recentFiles, path, isFolder = false)
  saveRecentFiles(app.recentFiles)
  app.welcomeScreen.updateRecentFilesWithPins(recentItems(app.recentFiles), app.config.pinnedRecentFiles)


proc addRecentFolder*(app: App, path: string) =
  app.recentFiles = addToRecentFiles(app.recentFiles, path, isFolder = true)
  saveRecentFiles(app.recentFiles)
  app.welcomeScreen.updateRecentFilesWithPins(recentItems(app.recentFiles), app.config.pinnedRecentFiles)


proc offsetAtPos(text: string; line, col: int): int =
  var currLine = 0
  var currCol = 0
  var i = 0
  while i < text.len:
    if currLine == line and currCol == col:
      return i
    if text[i] == '\n':
      inc currLine
      currCol = 0
    else:
      inc currCol
    inc i
  return text.len


proc bufferPosToLineCol(text: string; pos: int): tuple[line, col: int] =
  if pos <= 0:
    return (0, 0)
  if pos >= text.len:
    result.line = countLines(text) - 1
    var lastNl = -1
    for i in 0 ..< text.len:
      if text[i] == '\n':
        lastNl = i
    result.col = text.len - lastNl - 1
    return
  result.line = countLines(text[0 ..< pos]) - 1
  var lastNl = -1
  for i in 0 ..< pos:
    if text[i] == '\n':
      lastNl = i
  result.col = pos - lastNl - 1


proc applyLineDecorations(app: App; idx: int) =
  app.buffers[idx].ed.clearLineDecorations()
  for line in app.lastDiagLines[idx]:
    app.buffers[idx].ed.setLineDecoration(line, color(243, 139, 168))
  for dl in app.lastDiffLines[idx]:
    case dl.kind
    of 'A':
      app.buffers[idx].ed.setLineDecoration(dl.line, currentTheme.getColor(tcSuccess))
    of 'M':
      app.buffers[idx].ed.setLineDecoration(dl.line, currentTheme.getColor(tcWarning))
    else:
      discard


proc openBuffer(app: App, path: string): int =
  let active = app.activePaneNode()
  if active != nil:
    for bufferId in active.pane.bufferIds:
      let i = app.bufferIndexById(bufferId)
      if i >= 0 and app.buffers[i].path == path and app.buffers[i].mdPreview == nil:
        app.switchBuffer(i)
        return i
  for i, b in app.buffers:
    if b.path == path and b.mdPreview == nil:
      result = app.cloneBufferIntoPane(i, app.activePaneId)
      app.switchBuffer(result)
      return result
  # Image files bypass binary check
  let isImg = path.len > 0 and isImageFile(path)
  if path.len > 0 and not isImg and isBinaryFile(path):
    return -1

  if isImg:
    let img = loadImageData(path)
    if img == nil:
      discard app.notificationManager.error("Failed to load image: " & path.extractFilename)
      return -1
    var ed = createSynEdit(app.font, app.editorTheme())
    result = app.addAppBuffer(Buffer(
      documentId: -1, ed: ed, path: path,
      isPinned: path in app.config.pinnedTabs,
      isImage: true, image: img,
      imageWidth: img.width, imageHeight: img.height))
    app.switchBuffer(result)
    app.buffers[result].lastSaveTick = getTicks()
    return result

  var ed = createSynEdit(app.font, app.editorTheme())
  ed.showLineNumbers = app.config.showLineNumbers
  ed.lang = filePathToLanguage(path)
  ed.tabSize = app.config.tabSize
  ed.smartIndent = app.config.autoIndent
  ed.indentHook = driftIndentHook
  if fileExists(path):
    try:
      ed.loadFromFile(path)
    except CatchableError as err:
      discard app.notificationManager.error("Failed to load " & path.extractFilename & ": " & err.msg)
      return -1
  result = app.addAppBuffer(Buffer(documentId: -1, ed: ed, path: path,
    isPinned: path in app.config.pinnedTabs))
  if path.len > 0:
    app.lastDiffLines[result] = getDiffLines(path)
  app.switchBuffer(result)
  app.buffers[result].lastSaveTick = getTicks()

  # Start LSP for supported languages
  let lang = languageIdFor(path)
  let server = app.lspServerForLanguage(lang)
  if server.len > 0:
    if app.lspThread.isNil and not app.lspStarting:
      stderr.writeLine("[app] starting LSP thread: " & lspExeFor(server) & " language: " & lang)
      app.lspServer = server
      app.lspLanguage = lang
      app.lspThread = newLSPThread(lspExeFor(server), lang, app.config.lspConfig)
      app.lspStarting = true
    elif app.lspThread != nil and app.lspThread.isReady.load(moAcquire):
      app.lspThread.notifyDidOpen(path, ed.fullText())


proc newBuffer(app: App) =
  var ed = createSynEdit(app.font, app.editorTheme())
  ed.showLineNumbers = app.config.showLineNumbers
  ed.lang = langNim
  ed.tabSize = app.config.tabSize
  ed.smartIndent = app.config.autoIndent
  ed.indentHook = driftIndentHook
  let idx = app.addAppBuffer(Buffer(documentId: -1, ed: ed, path: "", isImage: false))
  app.switchBuffer(idx)
  app.buffers[idx].lastSaveTick = getTicks()


proc saveCurrentBuffer(app: App): bool =
  saveBuffer(app, app.currentBuffer)


proc saveAsDialog*(app: App) =
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return
  let defaultName = if app.buffers[app.currentBuffer].path.len > 0:
                      app.buffers[app.currentBuffer].path.extractFilename
                    else: "untitled.nim"
  var ext = defaultName.splitFile.ext
  if ext.len > 0 and ext[0] == '.': ext = ext[1..^1]
  let di = DialogInfo(kind: dkSaveFile, title: "Save File", extension: ext)
  let res = show(di)
  if res.isNone: return
  let path = res.get()
  try:
    app.buffers[app.currentBuffer].ed.saveToFile(path)
  except CatchableError as err:
    discard app.notificationManager.error("Failed to save " & path.extractFilename & ": " & err.msg)
    return
  app.buffers[app.currentBuffer].documentId = app.buffers[app.currentBuffer].id
  app.buffers[app.currentBuffer].path = path
  app.buffers[app.currentBuffer].ed.setLanguage(filePathToLanguage(path))
  discard app.notificationManager.success("Saved " & path.extractFilename)
  app.markGitPanelDirty()
  app.lastDiffLines[app.currentBuffer] = getDiffLines(path)
  app.buffers[app.currentBuffer].lastSaveTick = getTicks()
  app.updateTitle()
  app.updateStatus()
  app.rebuildPaneTabs(app.activePaneId)
  app.updateBufferTab(app.currentBuffer)
  # Notify LSP about the new file path
  if app.lspThread != nil and app.lspThread.isReady.load(moAcquire):
    let lang = languageIdFor(path)
    if app.lspServerForLanguage(lang).len > 0:
      let text = app.buffers[app.currentBuffer].ed.fullText()
      app.lspThread.notifyDidOpen(path, text)


proc openFileDialog*(app: App): bool =
  let di = DialogInfo(kind: dkOpenFile, title: "Open File")
  let res = show(di)
  if res.isSome:
    let path = res.get()
    if fileExists(path):
      discard app.openBuffer(path)
      app.addRecentFile(path)
      return true
  false


proc openFolderDialog*(app: App): bool =
  let di = DialogInfo(kind: dkSelectFolder, title: "Open Folder")
  let res = show(di)
  if res.isSome:
    let path = res.get()
    if dirExists(path):
      app.fileExplorer.setRootPath(path)
      app.gitPanel.currentPath = path
      app.refreshGitPanelNow()
      app.searchPanel.workspaceRoot = path
      app.fileWatcher.addDir(path)
      app.recentFiles = addToRecentFiles(app.recentFiles, path, isFolder = true)
      saveRecentFiles(app.recentFiles)
      app.welcomeScreen.updateRecentFilesWithPins(recentItems(app.recentFiles), app.config.pinnedRecentFiles)
      return true
  false

# Public API


proc loadDiffContent(app: App; path: string; staged: bool) =
  ## Fetch git versions and populate the shared diff view.
  let repoRoot = if app.gitPanel.currentPath.len > 0: app.gitPanel.currentPath else: getCurrentDir()
  let (oldOutput, oldExit) = gitcmd.execGitCommand(
    if staged: @["show", ":" & path] else: @["show", "HEAD:" & path],
    repoRoot)
  let oldText = if oldExit == 0: oldOutput else: ""
  let fullPath = repoRoot / path
  var newText = ""
  if fileExists(fullPath):
    try:
      newText = readFile(fullPath)
    except CatchableError:
      discard
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return
  let idx = app.currentBuffer
  if app.buffers[idx].diffView == nil:
    app.buffers[idx].diffView = newDiffView(app.font, driftSyneditTheme())
    app.buffers[idx].diffView.onClose = proc() =
      if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
        if app.buffers[app.currentBuffer].diffPath.len > 0:
          app.closeBuffer(app.currentBuffer)
  app.diffView = app.buffers[idx].diffView
  app.diffView.oldPath = path
  app.diffView.newPath = path
  app.diffView.setText(oldText, newText)
  app.diffView.setLabels("Previous", "Current")


proc updateBreakpointMarkers(app: App; idx: int) =
  if idx < 0 or idx >= app.buffers.len or idx >= app.bufferMarkers.len:
    return
  let path = app.buffers[idx].path
  var bpMarkers: seq[tuple[a, b: int, color: screen.Color]] = @[]
  if path.len > 0:
    for bp in app.breakpoints:
      if bp.path == path and bp.enabled:
        let lineStart = offsetAtPos(app.buffers[idx].ed.fullText(), bp.line, 0)
        bpMarkers.add((lineStart, lineStart, screen.color(220, 90, 90, 255)))
  app.bufferMarkers[idx].setMarkers(msBreakpoint, bpMarkers)
  applyMarkers(app.buffers[idx].ed, app.bufferMarkers[idx])

proc saveBuffer(app: App, idx: int; silent: bool = false): bool =
  ## Save a specific buffer by index. Returns true on success.
  if idx < 0 or idx >= app.buffers.len:
    return false
  let b = app.buffers[idx]
  if b.path.len == 0:
    return false
  if b.isImage:
    if not silent:
      discard app.notificationManager.info("Images are read-only")
    return false
  try:
    app.buffers[idx].ed.saveToFile(b.path)
  except CatchableError as err:
    if not silent:
      discard app.notificationManager.error("Failed to save " & b.path.extractFilename & ": " & err.msg)
    return false
  if not silent:
    discard app.notificationManager.success("Saved " & b.path.extractFilename)
  app.externalChangeSuppressed.incl(b.path)
  app.markGitPanelDirty()
  app.lastDiffLines[idx] = getDiffLines(b.path)
  app.buffers[idx].lastSaveTick = getTicks()
  app.updateBufferTab(idx)
  for i in 0 ..< app.buffers.len:
    if i != idx and app.buffers[i].documentId == b.documentId:
      app.buffers[i].ed.saveToFile(b.path)
      app.buffers[i].lastSaveTick = getTicks()
      app.buffers[i].lastChanged = false
      app.lastDiffLines[i] = app.lastDiffLines[idx]
      app.updateBufferTab(i)
  if app.lspThread != nil and app.lspThread.isReady.load(moAcquire):
    let lang = languageIdFor(b.path)
    if app.lspServerForLanguage(lang).len > 0:
      let text = app.buffers[idx].ed.fullText()
      app.lspThread.notifyDidChange(b.path, text)
  return true


proc checkAutoSave(app: App) =
  ## Save dirty buffers after the configured auto-save delay.
  if app.config.autoSave != "afterDelay":
    return
  let now = getTicks()
  for i in 0 ..< app.buffers.len:
    let b = app.buffers[i]
    if b.path.len == 0 or b.isImage or b.diffPath.len > 0:
      continue
    if not b.ed.changed:
      continue
    if b.lastSaveTick >= b.lastEditTick:
      continue
    if now - b.lastEditTick > app.config.autoSaveDelayMs:
      discard app.saveBuffer(i, silent = true)

