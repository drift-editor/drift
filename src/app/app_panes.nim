proc bufferIndexById(app: App; bufferId: int): int =
  for i, b in app.buffers:
    if b.id == bufferId:
      return i
  -1

proc paneIdForBuffer(app: App; bufferId: int): int =
  for paneId in app.editorTree.paneIds():
    let node = app.editorTree.findPaneNode(paneId)
    if node != nil and bufferId in node.pane.bufferIds:
      return paneId
  -1

proc activePaneNode(app: App): EditorPaneNode =
  app.editorTree.findPaneNode(app.activePaneId)

proc ensurePaneTabBar(app: App; paneId: int): TabBar =
  if paneId notin app.paneTabBars:
    let bar = newTabBar()
    bar.onTabChange = proc(id: string) =
      try:
        app.switchBuffer(app.bufferIndexById(parseInt(id)))
      except ValueError:
        discard
    bar.onTabClose = proc(id: string) =
      try:
        app.closeBuffer(app.bufferIndexById(parseInt(id)))
      except ValueError:
        discard
    bar.onTabMiddleClose = bar.onTabClose
    app.paneTabBars[paneId] = bar
  app.paneTabBars[paneId]

proc rebuildPaneTabs(app: App; paneId: int) =
  let node = app.editorTree.findPaneNode(paneId)
  if node == nil or node.kind != epnLeaf:
    return
  let bar = app.ensurePaneTabBar(paneId)
  let onChange = bar.onTabChange
  let onClose = bar.onTabClose
  let onMiddleClose = bar.onTabMiddleClose
  bar.onTabChange = nil
  bar.onTabClose = nil
  bar.onTabMiddleClose = nil
  bar.clearTabs()
  for bufferId in node.pane.bufferIds:
    let idx = app.bufferIndexById(bufferId)
    if idx >= 0:
      let b = app.buffers[idx]
      let name = if b.path.len > 0: b.path.extractFilename else: "untitled"
      discard bar.addTab($bufferId, name)
      bar.updateTabModified($bufferId, b.ed.changed)
  if node.pane.activeBufferId >= 0:
    discard bar.setActiveTab($node.pane.activeBufferId)
  bar.onTabChange = onChange
  bar.onTabClose = onClose
  bar.onTabMiddleClose = onMiddleClose

proc updateBufferTab(app: App; idx: int) =
  if idx < 0 or idx >= app.buffers.len:
    return
  let b = app.buffers[idx]
  let paneId = app.paneIdForBuffer(b.id)
  if paneId >= 0:
    let bar = app.ensurePaneTabBar(paneId)
    let name = if b.path.len > 0: b.path.extractFilename else: "untitled"
    bar.updateTabTitle($b.id, name)
    bar.updateTabModified($b.id, b.ed.changed)

proc focusPane(app: App; paneId: int) =
  let node = app.editorTree.findPaneNode(paneId)
  if node == nil or node.kind != epnLeaf:
    return
  app.activePaneId = paneId
  app.currentBuffer = app.bufferIndexById(node.pane.activeBufferId)
  app.tabBar = app.ensurePaneTabBar(paneId)
  app.diffView = if app.currentBuffer >= 0: app.buffers[app.currentBuffer].diffView else: nil
  app.clearHoverState()
  app.updateStatus()
  app.updateTitle()
  if app.currentBuffer >= 0:
    app.updateBreakpointMarkers(app.currentBuffer)
    discard app.tabBar.setActiveTab($node.pane.activeBufferId)
    if app.searchPanel.inline:
      let b = app.buffers[app.currentBuffer]
      if b.isImage or b.diffPath.len > 0:
        app.searchPanel.hide(nil)
      else:
        app.searchPanel.findAll(addr app.buffers[app.currentBuffer].ed)

proc addAppBuffer(app: App; buffer: Buffer): int =
  var b = buffer
  b.id = app.nextBufferId
  inc app.nextBufferId
  if b.documentId < 0:
    b.documentId = b.id
  b.syncedCacheId = b.ed.cacheId
  app.buffers.add(b)
  app.bufferMarkers.add(initBufferMarkers())
  app.lastColorScanCacheIds.add(-1)
  app.lastDiagLines.add(@[])
  app.lastDiffLines.add(@[])
  app.bufferLines.add(@[])
  result = app.buffers.high
  let node = app.activePaneNode()
  if node != nil:
    node.pane.addBuffer(b.id)
    app.rebuildPaneTabs(node.pane.id)

proc cloneBufferIntoPane(app: App; sourceIdx, paneId: int): int =
  if sourceIdx < 0 or sourceIdx >= app.buffers.len:
    return -1
  var b = app.buffers[sourceIdx]
  b.id = -1
  b.documentId = app.buffers[sourceIdx].documentId
  b.lastChanged = app.buffers[sourceIdx].ed.changed
  if b.diffView != nil:
    let dv = newDiffView(app.font, driftSyneditTheme())
    dv[] = b.diffView[]
    b.diffView = dv
  let previousPane = app.activePaneId
  app.activePaneId = paneId
  result = app.addAppBuffer(b)
  app.activePaneId = previousPane
  let node = app.editorTree.findPaneNode(paneId)
  if node != nil:
    node.pane.addBuffer(app.buffers[result].id)
  app.bufferMarkers[result] = app.bufferMarkers[sourceIdx]
  app.lastColorScanCacheIds[result] = app.lastColorScanCacheIds[sourceIdx]
  app.lastDiagLines[result] = app.lastDiagLines[sourceIdx]
  app.lastDiffLines[result] = app.lastDiffLines[sourceIdx]
  app.bufferLines[result] = app.bufferLines[sourceIdx]
  app.rebuildPaneTabs(paneId)

proc copyTextPreservingView(app: App; targetIdx: int; text: string; changed: bool) =
  let line = app.buffers[targetIdx].ed.currentLine
  let col = app.buffers[targetIdx].ed.currentCol
  let firstLine = app.buffers[targetIdx].ed.firstLine.int
  app.buffers[targetIdx].ed.setText(text)
  app.buffers[targetIdx].ed.gotoLine(line + 1, col)
  let maxFirstLine = max(0, text.countLines() - 1)
  let restoredFirstLine = min(firstLine, maxFirstLine)
  app.buffers[targetIdx].ed.firstLine = restoredFirstLine.Natural
  app.buffers[targetIdx].ed.firstLineOffset = offsetAtPos(text, restoredFirstLine, 0).Natural
  if changed:
    app.buffers[targetIdx].ed.markChanged()
  app.buffers[targetIdx].syncedCacheId = app.buffers[targetIdx].ed.cacheId
  app.buffers[targetIdx].lastChanged = app.buffers[targetIdx].ed.changed
  app.updateBufferTab(targetIdx)
  if targetIdx == app.currentBuffer:
    app.updateTitle()
    app.updateStatus()

proc reloadBufferFromDisk(app: App; idx: int; path: string): bool =
  ## Reload buffer text from disk while keeping the view and cursor position.
  if idx < 0 or idx >= app.buffers.len:
    return false
  var text: string
  try:
    text = readFile(path)
  except CatchableError:
    return false
  app.copyTextPreservingView(idx, text, false)
  app.buffers[idx].lastSaveTick = getTicks()
  app.buffers[idx].lastChanged = false
  app.lastDiffLines[idx] = getDiffLines(path)
  app.externalChangeSuppressed.excl(path)
  app.externalChangePending.excl(path)
  true

proc handleWatchedFileModified*(app: App; path: string) =
  ## React to a file-watcher event for a path. A watcher notification caused by
  ## Drift's own save is ignored when disk content already matches the buffer;
  ## external reloads preserve cursor/scroll instead of resetting setText's view.
  if not path.fileExists:
    return
  for i, b in app.buffers:
    if b.path == path and not b.isImage and b.diffPath.len == 0:
      var diskText = ""
      var readable = true
      try:
        diskText = readFile(path)
      except CatchableError:
        readable = false
      if not readable:
        break
      if diskText == app.buffers[i].ed.fullText():
        # Same content (usually our own save landing on disk): do not reload.
        app.buffers[i].lastSaveTick = getTicks()
        app.buffers[i].lastChanged = false
        app.externalChangeSuppressed.excl(path)
        app.externalChangePending.excl(path)
      elif not app.buffers[i].ed.changed:
        discard app.reloadBufferFromDisk(i, path)
        app.updateBufferTab(i)
        if i == app.currentBuffer:
          app.updateTitle()
          app.updateStatus()
      else:
        if app.config.fileWatcherAutoReload:
          if path notin app.externalChangePending:
            let wasSuppressed = path in app.externalChangeSuppressed
            if wasSuppressed:
              app.externalChangeSuppressed.excl(path)
            if not wasSuppressed:
              let reloadPath = path
              let bufferId = app.buffers[i].id
              let filename = reloadPath.extractFilename
              let dlg = newDialog("File Changed Externally", filename & " has changed on disk. Reload and discard your changes?", app.uiFont)
              dlg.buttons = @[
                DialogButton(label: "Reload", result: drOk, isDefault: true),
                DialogButton(label: "Keep", result: drCancel, isCancel: true)
              ]
              dlg.onResult = proc(res: DialogResult) =
                app.externalChangePending.excl(reloadPath)
                let bufferIdx = app.bufferIndexById(bufferId)
                if res == drOk and bufferIdx >= 0 and app.buffers[bufferIdx].path == reloadPath:
                  discard app.reloadBufferFromDisk(bufferIdx, reloadPath)
                  app.updateBufferTab(bufferIdx)
                  if bufferIdx == app.currentBuffer:
                    app.updateTitle()
                    app.updateStatus()
                elif res == drCancel:
                  app.externalChangeSuppressed.incl(reloadPath)
              dlg.centerOnScreen(app.width, app.height)
              app.externalChangePending.incl(reloadPath)
              app.dialogManager.show(dlg)
        else:
          discard app.notificationManager.warning("File changed externally: " & path.extractFilename & " — reload skipped (unsaved changes)")
      break

proc syncDocumentViews(app: App) =
  var order: seq[int]
  if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
    order.add(app.currentBuffer)
  for i in 0 ..< app.buffers.len:
    if i != app.currentBuffer:
      order.add(i)
  for sourceIdx in order:
    if sourceIdx >= app.buffers.len:
      continue
    let source = app.buffers[sourceIdx]
    if source.isImage or source.diffPath.len > 0 or source.ed.cacheId == source.syncedCacheId:
      continue
    let text = source.ed.fullText()
    let changed = source.ed.changed
    for targetIdx in 0 ..< app.buffers.len:
      if targetIdx != sourceIdx and
         app.buffers[targetIdx].documentId == source.documentId:
        app.copyTextPreservingView(targetIdx, text, changed)
    app.buffers[sourceIdx].syncedCacheId = source.ed.cacheId

proc splitActiveEditor(app: App; orientation: SplitOrientation) =
  let sourceIdx = app.currentBuffer
  let sourceBufferId = if sourceIdx >= 0: app.buffers[sourceIdx].id else: -1
  let newPaneId = app.nextPaneId
  if not app.editorTree.splitPane(app.activePaneId, newPaneId, orientation):
    return
  inc app.nextPaneId
  discard app.ensurePaneTabBar(newPaneId)
  if sourceIdx >= 0:
    let newNode = app.editorTree.findPaneNode(newPaneId)
    discard newNode.pane.removeBuffer(sourceBufferId)
    discard app.cloneBufferIntoPane(sourceIdx, newPaneId)
  app.focusPane(newPaneId)

proc focusNextEditor(app: App) =
  let nextId = app.editorTree.nextPaneId(app.activePaneId)
  if nextId >= 0:
    app.focusPane(nextId)
    app.focus = afEditor

proc focusPreviousEditor(app: App) =
  let previousId = app.editorTree.previousPaneId(app.activePaneId)
  if previousId >= 0:
    app.focusPane(previousId)
    app.focus = afEditor

proc moveActiveTabToNextPane(app: App) =
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return
  let bufferId = app.buffers[app.currentBuffer].id
  let sourceId = app.activePaneId
  let targetId = app.editorTree.nextPaneId(sourceId)
  if targetId < 0 or targetId == sourceId:
    return
  let source = app.editorTree.findPaneNode(sourceId)
  let target = app.editorTree.findPaneNode(targetId)
  discard source.pane.removeBuffer(bufferId)
  target.pane.addBuffer(bufferId)
  app.rebuildPaneTabs(sourceId)
  app.rebuildPaneTabs(targetId)
  app.focusPane(targetId)
  app.focus = afEditor

proc closeActivePane(app: App) =
  if app.editorTree == nil or app.editorTree.kind == epnLeaf:
    return
  let closingId = app.activePaneId
  let node = app.editorTree.findPaneNode(closingId)
  if node == nil:
    return
  let focusTarget = app.editorTree.nextPaneId(closingId)
  let bufferIds = node.pane.bufferIds
  for bufferId in bufferIds:
    app.closeBuffer(app.bufferIndexById(bufferId), closeEmptyPane = false)
  var newTree = app.editorTree
  discard newTree.removePane(closingId)
  app.editorTree = newTree
  app.paneTabBars.del(closingId)
  if focusTarget >= 0 and app.editorTree.findPaneNode(focusTarget) != nil:
    app.focusPane(focusTarget)
  else:
    app.currentBuffer = -1
    app.activePaneId = -1

proc editorLayoutFor(app: App; bounds: coords.Rect): EditorLayout =
  layoutEditor(app.editorTree, PaneBounds(x: bounds.x, y: bounds.y, w: bounds.w, h: bounds.h))

proc paneBoundsFor(app: App; layout: EditorLayout; paneId: int): PaneBounds =
  for entry in layout.panes:
    if entry.paneId == paneId:
      return entry.bounds

proc paneTabsBounds(app: App; layout: EditorLayout; paneId: int): coords.Rect =
  let b = app.paneBoundsFor(layout, paneId)
  rect(b.x, b.y, b.w, min(TopBarHeight, b.h))

proc paneEditorBounds(app: App; layout: EditorLayout; paneId: int): coords.Rect =
  let b = app.paneBoundsFor(layout, paneId)
  var y = b.y + min(TopBarHeight, b.h)
  var h = max(0, b.h - TopBarHeight)
  if paneId == app.activePaneId and app.searchPanel.isVisible and app.searchPanel.inline:
    y += InlineSearchHeight
    h = max(0, h - InlineSearchHeight)
  rect(b.x, y, b.w, h)

proc inlineSearchBoundsFor(app: App; layout: EditorLayout): coords.Rect =
  let tabs = app.paneTabsBounds(layout, app.activePaneId)
  rect(tabs.x, tabs.y + tabs.h, tabs.w, InlineSearchHeight)

proc activatePaneAt(app: App; layout: EditorLayout; x, y: int): bool =
  for entry in layout.panes:
    let b = entry.bounds
    if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h:
      app.focusPane(entry.paneId)
      return true
  false
