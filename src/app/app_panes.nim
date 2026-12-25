proc paneTabsBounds(app: App; layout: EditorLayout; paneId: int): coords.Rect
proc requestCloseBuffer*(app: App; idx: int)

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
        app.requestCloseBuffer(app.bufferIndexById(parseInt(id)))
      except ValueError:
        discard
    bar.onTabMiddleClose = bar.onTabClose
    app.paneTabBars[paneId] = bar
  app.paneTabBars[paneId]

proc syncPaneOrderFromTabBar*(app: App; paneId: int) =
  ## Mirror the tab bar order (pinned first, user reorders) into pane state.
  let node = app.editorTree.findPaneNode(paneId)
  if node == nil or node.kind != epnLeaf:
    return
  let bar = app.ensurePaneTabBar(paneId)
  var ordered: seq[int] = @[]
  for tab in bar.tabs:
    try:
      let bid = parseInt(tab.id)
      if bid in node.pane.bufferIds and bid notin ordered:
        ordered.add bid
    except ValueError:
      discard
  for bid in node.pane.bufferIds:
    if bid notin ordered:
      ordered.add bid
  node.pane.bufferIds = ordered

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
      let name = if b.mdPreview != nil: "Preview: " & b.mdPreview.sourceTitle
                 elif b.path.len > 0: b.path.extractFilename else: "untitled"
      let tab = newTab($bufferId, name)
      tab.isPinned = b.isPinned
      tab.isModified = b.mdPreview == nil and b.ed.changed
      bar.addTab(tab)
  if node.pane.activeBufferId >= 0:
    discard bar.setActiveTab($node.pane.activeBufferId)
  bar.onTabChange = onChange
  bar.onTabClose = onClose
  bar.onTabMiddleClose = onMiddleClose
  app.syncPaneOrderFromTabBar(paneId)

proc persistPinnedTabs(app: App) =
  saveAppConfig(app)

proc setBufferPinned*(app: App; bufferId: int; pinned: bool;
                      persist = true): bool =
  ## Pin/unpin a buffer (and other split views of the same file) in every
  ## pane that shows it, and persist file-backed pin state so it survives
  ## workspace sessions.
  let idx = app.bufferIndexById(bufferId)
  if idx < 0:
    return false
  let path = app.buffers[idx].path
  let documentId = app.buffers[idx].documentId
  var affectedIds: seq[int] = @[]
  for i, b in app.buffers:
    if i == idx or (if path.len > 0: b.path == path else: b.documentId == documentId):
      if b.id notin affectedIds:
        affectedIds.add b.id
  var changed = false
  for bid in affectedIds:
    let i = app.bufferIndexById(bid)
    if i >= 0 and app.buffers[i].isPinned != pinned:
      app.buffers[i].isPinned = pinned
      changed = true
  var configChanged = false
  if path.len > 0:
    if pinned:
      if path notin app.config.pinnedTabs:
        app.config.pinnedTabs.add(path)
        configChanged = true
    else:
      let before = app.config.pinnedTabs.len
      app.config.pinnedTabs.keepItIf(it != path)
      configChanged = app.config.pinnedTabs.len != before
  if not changed and not configChanged:
    return true
  for bid in affectedIds:
    let tabId = $bid
    for paneId in app.editorTree.paneIds():
      let bar = app.ensurePaneTabBar(paneId)
      if bar.tabIndex(tabId) >= 0:
        discard bar.setTabPinned(tabId, pinned)
        app.syncPaneOrderFromTabBar(paneId)
  if configChanged and persist:
    app.persistPinnedTabs()
  true

proc setTabPinnedById*(app: App; tabId: string; pinned: bool;
                       persist = true): bool =
  try:
    app.setBufferPinned(parseInt(tabId), pinned, persist)
  except ValueError:
    false

proc toggleTabPinnedById*(app: App; tabId: string): bool =
  try:
    let bid = parseInt(tabId)
    let idx = app.bufferIndexById(bid)
    if idx < 0:
      return false
    app.setBufferPinned(bid, not app.buffers[idx].isPinned)
  except ValueError:
    false

proc activeTabId*(app: App): string =
  if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
    return $app.buffers[app.currentBuffer].id
  if app.activePaneId in app.paneTabBars:
    app.paneTabBars[app.activePaneId].activeTabId
  else:
    ""

proc pinActiveTab*(app: App): bool =
  let tabId = app.activeTabId()
  if tabId.len == 0: return false
  app.setTabPinnedById(tabId, true)

proc unpinActiveTab*(app: App): bool =
  let tabId = app.activeTabId()
  if tabId.len == 0: return false
  app.setTabPinnedById(tabId, false)

proc toggleActiveTabPinned*(app: App): bool =
  let tabId = app.activeTabId()
  if tabId.len == 0: return false
  app.toggleTabPinnedById(tabId)

proc updateBufferTab(app: App; idx: int) =
  if idx < 0 or idx >= app.buffers.len:
    return
  let b = app.buffers[idx]
  let paneId = app.paneIdForBuffer(b.id)
  if paneId >= 0:
    let bar = app.ensurePaneTabBar(paneId)
    let name = if b.mdPreview != nil: "Preview: " & b.mdPreview.sourceTitle
               elif b.path.len > 0: b.path.extractFilename else: "untitled"
    bar.updateTabTitle($b.id, name)
    bar.updateTabModified($b.id, b.mdPreview == nil and b.ed.changed)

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
      if b.isImage or b.diffPath.len > 0 or b.mdPreview != nil:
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
  if b.mdPreview != nil:
    b.mdPreview = b.mdPreview.clonePreview()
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

proc copyTextPreservingView(app: App; targetIdx: int; text: string; changed: bool;
                            eolOverride = ""; encodingOverride = "") =
  let line = app.buffers[targetIdx].ed.currentLine
  let col = app.buffers[targetIdx].ed.currentCol
  let firstLine = app.buffers[targetIdx].ed.firstLine.int
  app.buffers[targetIdx].ed.setText(text)
  if eolOverride.len > 0:
    app.buffers[targetIdx].ed.eol = eolOverride
  if encodingOverride.len > 0:
    app.buffers[targetIdx].ed.encoding = encodingOverride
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

proc reloadBufferWithEncoding*(app: App; idx: int; encoding: string): bool =
  ## Re-open a buffer from disk using an explicitly selected encoding.
  ## On failure the buffer and file are left untouched and an actionable
  ## error notification is shown.
  if idx < 0 or idx >= app.buffers.len:
    return false
  let b = app.buffers[idx]
  if b.isImage or b.diffPath.len > 0 or b.mdPreview != nil:
    return false
  if b.path.len == 0 or not fileExists(b.path):
    if app.notificationManager != nil:
      discard app.notificationManager.error("Cannot re-open: file is not on disk")
    return false
  var raw = ""
  try:
    raw = readFile(b.path)
  except IOError as err:
    if app.notificationManager != nil:
      discard app.notificationManager.error("Failed to read " & b.path.extractFilename & ": " & err.msg)
    return false
  let decoded = decodeFileBytes(raw, encoding)
  if decoded.error.len > 0:
    if app.notificationManager != nil:
      discard app.notificationManager.error(
        "Cannot re-open as " & normalizeEncodingName(encoding) & ": " & decoded.error)
    return false
  if decoded.binary:
    if app.notificationManager != nil:
      discard app.notificationManager.error(
        "Cannot re-open as " & normalizeEncodingName(encoding) & ": file appears to be binary")
    return false
  app.copyTextPreservingView(idx, decoded.text, false, "", decoded.encoding)
  app.buffers[idx].lastSaveTick = getTicks()
  app.buffers[idx].lastChanged = false
  app.lastDiffLines[idx] = getDiffLines(b.path)
  app.externalChangeSuppressed.incl(b.path)
  app.updateBufferTab(idx)
  if idx == app.currentBuffer:
    app.updateTitle()
    app.updateStatus()
  if app.notificationManager != nil:
    discard app.notificationManager.info("Re-opened as " & decoded.encoding)
  true

proc convertBufferEncoding*(app: App; idx: int; encoding: string): bool =
  ## Validate that the buffer can be saved in `encoding`, then switch its
  ## save encoding. The change is marked dirty; saving applies the conversion.
  if idx < 0 or idx >= app.buffers.len:
    return false
  let target = normalizeEncodingName(encoding)
  if not isSupportedEncoding(target):
    if app.notificationManager != nil:
      discard app.notificationManager.error("Unsupported encoding: " & encoding)
    return false
  let ed = addr app.buffers[idx].ed
  if app.buffers[idx].isImage or app.buffers[idx].diffPath.len > 0 or
     app.buffers[idx].mdPreview != nil:
    return false
  if target == ed[].encoding:
    if app.notificationManager != nil:
      discard app.notificationManager.info("Already " & target)
    return true
  let encoded = encodeTextBytes(ed[].fullText, target, ed[].eol)
  if encoded.error.len > 0:
    if app.notificationManager != nil:
      discard app.notificationManager.error("Cannot convert to " & target & ": " & encoded.error)
    return false
  let docId = app.buffers[idx].documentId
  for i in 0 ..< app.buffers.len:
    if app.buffers[i].documentId == docId and not app.buffers[i].isImage:
      app.buffers[i].ed.encoding = target
      app.buffers[i].ed.markChanged()
      app.buffers[i].lastChanged = true
      app.updateBufferTab(i)
  if idx == app.currentBuffer:
    app.updateTitle()
    app.updateStatus()
  if app.notificationManager != nil:
    discard app.notificationManager.info("Converted to " & target & " (save to apply)")
  true

proc makeReopenEncodingAction*(app: App; encoding: string): proc() =
  result = proc() =
    if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
      discard app.reloadBufferWithEncoding(app.currentBuffer, encoding)

proc makeConvertEncodingAction*(app: App; encoding: string): proc() =
  result = proc() =
    if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
      discard app.convertBufferEncoding(app.currentBuffer, encoding)

proc reloadBufferFromDisk(app: App; idx: int; path: string): bool =
  ## Reload buffer text from disk while keeping the view and cursor position.
  if idx < 0 or idx >= app.buffers.len:
    return false
  var raw: string
  try:
    raw = readFile(path)
  except CatchableError:
    return false
  let decoded = decodeFileBytes(raw, "auto")
  if decoded.error.len > 0 or decoded.binary:
    return false
  app.copyTextPreservingView(idx, decoded.text, false, "", decoded.encoding)
  app.buffers[idx].lastSaveTick = getTicks()
  app.buffers[idx].lastChanged = false
  app.lastDiffLines[idx] = getDiffLines(path)
  app.externalChangeSuppressed.excl(path)
  app.externalChangePending.excl(path)
  if app.lspThread != nil and app.lspThread.isReady.load(moAcquire):
    let lang = languageIdFor(path)
    if lang == app.lspLanguage and app.lspServerForLanguage(lang).len > 0:
      app.lspThread.notifyDidChange(path, app.buffers[idx].ed.fullText())
  true

proc handleWatchedFileModified*(app: App; path: string) =
  ## React to a file-watcher event for a path. A watcher notification caused by
  ## Drift's own save is ignored when disk content already matches the buffer;
  ## external reloads preserve cursor/scroll instead of resetting setText's view.
  if not path.fileExists:
    return
  for i, b in app.buffers:
    if b.path == path and not b.isImage and b.diffPath.len == 0 and b.mdPreview == nil:
      var diskText = ""
      var readable = true
      try:
        diskText = readFile(path)
      except CatchableError:
        readable = false
      if not readable:
        break
      let decoded = decodeFileBytes(diskText, "auto")
      if decoded.error.len > 0 or decoded.binary:
        break
      if normalizeNewlines(decoded.text) == app.buffers[i].ed.fullText():
        # Same content (usually our own save landing on disk): do not reload.
        app.buffers[i].lastSaveTick = getTicks()
        app.buffers[i].lastChanged = false
        app.buffers[i].ed.encoding = decoded.encoding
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
    if source.isImage or source.diffPath.len > 0 or source.mdPreview != nil or
       source.ed.cacheId == source.syncedCacheId:
      continue
    let text = source.ed.fullText()
    let changed = source.ed.changed
    for targetIdx in 0 ..< app.buffers.len:
      if targetIdx != sourceIdx and
         app.buffers[targetIdx].documentId == source.documentId:
        app.copyTextPreservingView(targetIdx, text, changed, source.ed.eol,
                                   source.ed.encoding)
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

proc requestQuitConfirmation*(app: App): bool =
  ## Returns true when it is safe to exit immediately. If any buffer has
  ## unsaved changes, opens a Save / Don't Save / Cancel dialog and sets
  ## `app.quitRequested` once the user confirms.
  if app.dialogManager != nil and app.dialogManager.isModalActive():
    return false
  var dirtyIds: seq[int] = @[]
  var dirtyNames: seq[string] = @[]
  var seenDocs: seq[int] = @[]
  for b in app.buffers:
    if b.isImage or b.diffPath.len > 0 or b.mdPreview != nil or not b.ed.changed:
      continue
    if b.documentId in seenDocs:
      continue
    seenDocs.add b.documentId
    dirtyIds.add b.id
    dirtyNames.add(if b.path.len > 0: b.path.extractFilename else: "untitled")
  if dirtyIds.len == 0:
    return true
  let label = if dirtyIds.len == 1: "1 tab has unsaved changes: "
              else: $dirtyIds.len & " tabs have unsaved changes: "
  let message = label & dirtyNames.join(", ") & ". Save before quitting?"
  if app.dialogManager == nil:
    app.dialogManager = newDialogManager()
  let dlg = newSaveDialog(message, app.uiFont, proc(res: DialogResult) =
    if res == drCancel or res == drNone:
      return
    if res == drSave:
      for bid in dirtyIds:
        let idx = app.bufferIndexById(bid)
        if idx < 0:
          continue
        let b = app.buffers[idx]
        if b.path.len == 0 or b.isImage or b.diffPath.len > 0 or
           not app.saveBuffer(idx, silent = true):
          if app.notificationManager != nil:
            discard app.notificationManager.warning(
              "Some files could not be saved; quit cancelled")
          return
    app.quitRequested = true
  )
  dlg.centerOnScreen(app.width, app.height)
  app.dialogManager.show(dlg)
  false

proc closeBufferTargets(app: App; targetIds: seq[int];
                        closeEmptyPane = true): bool =
  result = true
  for bid in targetIds:
    let idx = app.bufferIndexById(bid)
    if idx >= 0:
      app.closeBuffer(idx, closeEmptyPane = closeEmptyPane)
    if app.bufferIndexById(bid) >= 0:
      result = false

proc requestCloseBufferIds*(app: App; targetIds: seq[int];
                            closeEmptyPane = true;
                            onFinished: proc(allClosed: bool) = nil) =
  ## Close a set of buffers, confirming first when any has unsaved changes.
  var ids: seq[int] = @[]
  for bid in targetIds:
    if bid notin ids and app.bufferIndexById(bid) >= 0:
      ids.add bid
  if ids.len == 0:
    if onFinished != nil: onFinished(true)
    return
  var dirtyIds: seq[int] = @[]
  var dirtyNames: seq[string] = @[]
  for bid in ids:
    let idx = app.bufferIndexById(bid)
    if idx < 0:
      continue
    let b = app.buffers[idx]
    if not b.isImage and b.diffPath.len == 0 and b.mdPreview == nil and b.ed.changed:
      # If another pane still shows the same document, closing this view
      # cannot lose the unsaved edits.
      var hasOtherView = false
      for other in app.buffers:
        if other.id notin ids and other.documentId == b.documentId:
          hasOtherView = true
          break
      if not hasOtherView:
        dirtyIds.add bid
        dirtyNames.add(if b.path.len > 0: b.path.extractFilename else: "untitled")
  if dirtyIds.len == 0:
    let allClosed = app.closeBufferTargets(ids, closeEmptyPane)
    if onFinished != nil: onFinished(allClosed)
    return
  let label = if dirtyIds.len == 1: "1 tab has unsaved changes: "
              else: $dirtyIds.len & " tabs have unsaved changes: "
  let message = label & dirtyNames.join(", ") & ". Save before closing?"
  if app.dialogManager == nil:
    app.dialogManager = newDialogManager()
  let dlg = newSaveDialog(message, app.uiFont, proc(res: DialogResult) =
    if res == drCancel or res == drNone:
      if onFinished != nil: onFinished(false)
      return
    var toClose = ids
    if res == drSave:
      var failed: seq[int] = @[]
      for bid in dirtyIds:
        let idx = app.bufferIndexById(bid)
        if idx < 0:
          continue
        let b = app.buffers[idx]
        if b.path.len == 0 or b.isImage or b.diffPath.len > 0:
          failed.add bid
        elif not app.saveBuffer(idx, silent = true):
          failed.add bid
      if failed.len > 0:
        toClose = toClose.filterIt(it notin failed)
        if app.notificationManager != nil:
          discard app.notificationManager.warning(
            $failed.len & " tab(s) could not be saved and were kept open")
    let allClosed = app.closeBufferTargets(toClose, closeEmptyPane)
    if onFinished != nil: onFinished(allClosed)
  )
  dlg.centerOnScreen(app.width, app.height)
  app.dialogManager.show(dlg)

proc requestCloseBuffer*(app: App; idx: int) =
  ## Close one buffer, prompting when it has unsaved changes.
  if idx < 0 or idx >= app.buffers.len:
    return
  app.requestCloseBufferIds(@[app.buffers[idx].id])

proc closeBulkInPane(app: App; paneId: int; anchorTabId: string;
                     mode: BulkCloseMode) =
  let bar = app.ensurePaneTabBar(paneId)
  let anchor = if anchorTabId.len > 0: anchorTabId else: bar.activeTabId
  let tabIds = bar.bulkCloseTargets(anchor, mode)
  var bufferIds: seq[int] = @[]
  for id in tabIds:
    try:
      bufferIds.add parseInt(id)
    except ValueError:
      discard
  app.requestCloseBufferIds(bufferIds)

proc closeOtherTabsInPane*(app: App; paneId: int; anchorTabId: string) =
  app.closeBulkInPane(paneId, anchorTabId, bcmOthers)

proc closeTabsRightOf*(app: App; paneId: int; anchorTabId: string) =
  app.closeBulkInPane(paneId, anchorTabId, bcmRight)

proc closeSavedTabsInPane*(app: App; paneId: int; anchorTabId = "") =
  app.closeBulkInPane(paneId, anchorTabId, bcmSaved)

proc closeAllTabsInPane*(app: App; paneId: int; anchorTabId = "") =
  app.closeBulkInPane(paneId, anchorTabId, bcmAll)

proc closeOtherTabs*(app: App) =
  app.closeOtherTabsInPane(app.activePaneId, app.activeTabId())

proc closeTabsToRight*(app: App) =
  app.closeTabsRightOf(app.activePaneId, app.activeTabId())

proc closeSavedTabs*(app: App) =
  app.closeSavedTabsInPane(app.activePaneId, app.activeTabId())

proc closeAllTabs*(app: App) =
  app.closeAllTabsInPane(app.activePaneId, app.activeTabId())

proc moveActiveTabLeft*(app: App): bool =
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return false
  let bufferId = app.buffers[app.currentBuffer].id
  let paneId = app.paneIdForBuffer(bufferId)
  if paneId < 0:
    return false
  let bar = app.ensurePaneTabBar(paneId)
  result = bar.moveTabLeft($bufferId)
  if result:
    app.syncPaneOrderFromTabBar(paneId)

proc moveActiveTabRight*(app: App): bool =
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return false
  let bufferId = app.buffers[app.currentBuffer].id
  let paneId = app.paneIdForBuffer(bufferId)
  if paneId < 0:
    return false
  let bar = app.ensurePaneTabBar(paneId)
  result = bar.moveTabRight($bufferId)
  if result:
    app.syncPaneOrderFromTabBar(paneId)

proc activateTabAtOffset(app: App; delta: int) =
  let bar = app.ensurePaneTabBar(app.activePaneId)
  if bar.tabs.len == 0:
    return
  var idx = -1
  let active = app.activeTabId()
  for i, tab in bar.tabs:
    if tab.id == active or tab.isActive:
      idx = i
      break
  if idx < 0:
    idx = 0
  let target = bar.tabs[(idx + delta + bar.tabs.len) mod bar.tabs.len]
  try:
    let bufferIdx = app.bufferIndexById(parseInt(target.id))
    if bufferIdx >= 0:
      app.switchBuffer(bufferIdx)
  except ValueError:
    discard

proc activateNextTab*(app: App) =
  app.activateTabAtOffset(1)

proc activatePreviousTab*(app: App) =
  app.activateTabAtOffset(-1)

proc moveBufferToPaneAt*(app: App; bufferId, sourcePaneId, targetPaneId,
                         targetIndex: int): bool =
  ## Move a buffer tab into another pane at the requested insertion slot.
  if sourcePaneId == targetPaneId:
    return false
  let source = app.editorTree.findPaneNode(sourcePaneId)
  let target = app.editorTree.findPaneNode(targetPaneId)
  if source == nil or target == nil or source.kind != epnLeaf or target.kind != epnLeaf:
    return false
  let bufferIdx = app.bufferIndexById(bufferId)
  if bufferIdx < 0:
    return false
  if bufferId notin source.pane.bufferIds:
    return false
  let targetBar = app.ensurePaneTabBar(targetPaneId)
  var targetOrder: seq[int] = @[]
  for tab in targetBar.tabs:
    try:
      let bid = parseInt(tab.id)
      if bid notin targetOrder:
        targetOrder.add bid
    except ValueError:
      discard
  if targetOrder.len == 0:
    for bid in target.pane.bufferIds:
      if bid notin targetOrder:
        targetOrder.add bid
  let insertAt = clamp(targetIndex, 0, targetOrder.len)
  targetOrder.insert(bufferId, insertAt)
  # Preserve the pinned-before-unpinned invariant in the destination pane.
  var ordered: seq[int] = @[]
  for bid in targetOrder:
    let idx = app.bufferIndexById(bid)
    if idx >= 0 and app.buffers[idx].isPinned:
      ordered.add bid
  for bid in targetOrder:
    let idx = app.bufferIndexById(bid)
    if idx >= 0 and not app.buffers[idx].isPinned:
      ordered.add bid
  target.pane.bufferIds = ordered
  discard source.pane.removeBuffer(bufferId)
  target.pane.activeBufferId = bufferId
  var sourceRemoved = false
  if source.pane.bufferIds.len == 0 and app.editorTree.paneIds().len > 1:
    var newTree = app.editorTree
    discard newTree.removePane(sourcePaneId)
    app.editorTree = newTree
    app.paneTabBars.del(sourcePaneId)
    sourceRemoved = true
  if not sourceRemoved:
    app.rebuildPaneTabs(sourcePaneId)
  app.rebuildPaneTabs(targetPaneId)
  app.focusPane(targetPaneId)
  true

proc tabDropTargetAt*(app: App; editorLayout: EditorLayout; x, y: int;
                      sourcePaneId: int): tuple[paneId, dropIndex: int] =
  ## Resolve which pane tab bar (or other pane body) a dragged tab is over.
  result = (-1, -1)
  for entry in editorLayout.panes:
    let tabsBounds = app.paneTabsBounds(editorLayout, entry.paneId)
    if tabsBounds.contains(point(x, y)):
      let bar = app.ensurePaneTabBar(entry.paneId)
      if bar.tabsDirty:
        bar.updateLayout(app.uiFont)
      return (entry.paneId, bar.insertionIndexAt(x))
  for entry in editorLayout.panes:
    if entry.paneId == sourcePaneId:
      continue
    let b = entry.bounds
    if rect(b.x, b.y, b.w, b.h).contains(point(x, y)):
      let bar = app.ensurePaneTabBar(entry.paneId)
      if bar.tabsDirty:
        bar.updateLayout(app.uiFont)
      return (entry.paneId, bar.tabs.len)

proc clearTabDragVisuals(app: App) =
  for _, bar in app.paneTabBars:
    if bar.draggingTabId.len > 0 or bar.dropIndex >= 0:
      bar.draggingTabId = ""
      bar.dropIndex = -1
      bar.tabsDirty = true

proc cancelTabDrag*(app: App) =
  app.clearTabDragVisuals()

proc finishTabDrag*(app: App; sourcePaneId: int; tabId: string;
                    targetPaneId, dropIndex: int): bool =
  app.clearTabDragVisuals()
  if tabId.len == 0 or targetPaneId < 0 or dropIndex < 0:
    return false
  if sourcePaneId == targetPaneId:
    let source = app.editorTree.findPaneNode(sourcePaneId)
    if source == nil or source.kind != epnLeaf:
      return false
    var found = false
    for bid in source.pane.bufferIds:
      if $bid == tabId:
        found = true
        break
    if not found:
      return false
    let bar = app.ensurePaneTabBar(sourcePaneId)
    result = bar.moveTabTo(tabId, dropIndex)
    if result:
      app.syncPaneOrderFromTabBar(sourcePaneId)
    return result
  var bufferId = -1
  try:
    bufferId = parseInt(tabId)
  except ValueError:
    return false
  app.moveBufferToPaneAt(bufferId, sourcePaneId, targetPaneId, dropIndex)

proc finishCloseActivePane(app: App; closingId, focusTarget: int) =
  if app.editorTree == nil or app.editorTree.findPaneNode(closingId) == nil:
    return
  var newTree = app.editorTree
  discard newTree.removePane(closingId)
  app.editorTree = newTree
  app.paneTabBars.del(closingId)
  if focusTarget >= 0 and app.editorTree.findPaneNode(focusTarget) != nil:
    app.focusPane(focusTarget)
  else:
    app.currentBuffer = -1
    app.activePaneId = -1

proc closeActivePane(app: App) =
  if app.editorTree == nil or app.editorTree.kind == epnLeaf:
    return
  let closingId = app.activePaneId
  let node = app.editorTree.findPaneNode(closingId)
  if node == nil:
    return
  let focusTarget = app.editorTree.nextPaneId(closingId)
  let bufferIds = node.pane.bufferIds
  if bufferIds.len == 0:
    app.finishCloseActivePane(closingId, focusTarget)
    return
  app.requestCloseBufferIds(bufferIds, closeEmptyPane = false,
    onFinished = proc(allClosed: bool) =
      if allClosed:
        app.finishCloseActivePane(closingId, focusTarget))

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
