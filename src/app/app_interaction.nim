## Central input dispatch, pointer-capture lifecycle, and app-level hit/cursor
## integration. Included into app.nim after the widgets and editor helpers.

proc cancelActiveInteraction*(app: App) =
  let ctl = app.interaction
  let active = ctl.cancelInteraction()
  if active.state == isIdle:
    return
  case active.kind
  of ikEditorSelect, ikEditorScrollbar:
    if active.ownerId == "terminal":
      app.term.cancelPointerInteraction()
      app.vterm.cancelSelection()
    elif active.paneId >= 0:
      let node = app.editorTree.findPaneNode(active.paneId)
      if node != nil:
        let idx = app.bufferIndexById(node.pane.activeBufferId)
        if idx >= 0 and idx < app.buffers.len:
          if app.buffers[idx].diffPath.len > 0 and app.buffers[idx].diffView != nil:
            app.buffers[idx].diffView.leftEd.cancelPointerInteraction()
            app.buffers[idx].diffView.rightEd.cancelPointerInteraction()
          else:
            app.buffers[idx].ed.cancelPointerInteraction()
  of ikWidgetDrag:
    if active.ownerId == "fileExplorer":
      app.fileExplorer.cancelPointerInteraction()
    elif active.ownerId == "aiPanel":
      app.aiPanel.cancelMouseSelection()
  of ikTabDrag:
    app.cancelTabDrag()
  else:
    discard

proc terminalContentBounds(layout: AppLayout): coords.Rect =
  rect(layout.term.x, layout.term.y + TerminalHeaderHeight, layout.term.w,
       max(0, layout.term.h - TerminalHeaderHeight))

proc handleTerminalInput(app: App; e: Event; layout: AppLayout): bool =
  if not app.showTerminal or app.bottomPanelTab in ["problems", "debug"]:
    return false
  if app.bottomPanelTab == "vterm":
    let bounds = terminalContentBounds(layout)
    let focused = app.focus == afTerminal or e.kind == MouseWheelEvent
    return app.vterm.handleInput(e, bounds, focused, app.term.cwd)
  let bounds = terminalContentBounds(layout)
  let focused = app.focus == afTerminal or e.kind == MouseWheelEvent
  let immediate = app.term.handleInput(e, bounds, focused)
  app.terminalInputActive = true
  app.terminalInputEvent = e
  app.terminalInputBounds = bounds
  app.terminalInputImmediate = immediate
  true

proc finishTerminalInput*(app: App; layout: AppLayout) =
  if not app.terminalInputActive:
    return
  app.terminalInputActive = false
  let bounds = app.terminalInputBounds
  let act = app.term.postRenderAction(app.terminalInputEvent, bounds,
                                      app.terminalInputImmediate)
  # F23 copy-on-select: a finished mouse selection goes straight to the clipboard
  if app.config.terminalCopyOnSelect and
     app.terminalInputEvent.kind == MouseUpEvent and app.term.ed.hasSelection:
    app.terminalCopySelection()
  case act.kind
  of openFile:
    if fileExists(act.file):
      discard app.openBuffer(act.file)
  of saveFile:
    discard app.saveCurrentBuffer()
  of ctrlClick:
    let b = app.term.ed
    var line = ""
    if act.pos >= 0 and act.pos < b.len:
      var a = act.pos
      while a > 0 and b[a-1] notin {' ', '\L', '\t'}: dec a
      var z = act.pos
      while z < b.len and b[z] notin {' ', '\L', '\t'}: inc z
      for k in a ..< z: line.add b[k]
    if line.len > 0:
      let parts = line.split(':')
      var path = parts[0]
      if not path.isAbsolute:
        path = app.term.cwd / path
      if fileExists(path):
        let idx = app.openBuffer(path)
        if idx >= 0 and app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
          var ln = 1
          var col = 0
          if parts.len >= 2:
            try: ln = parseInt(parts[1])
            except ValueError: discard
          if parts.len >= 3:
            try: col = parseInt(parts[2]) - 1
            except ValueError: discard
          app.gotoLineNav(app.currentBuffer, ln, max(col, 0))
  else:
    discard

proc routeEditorMouse(app: App; paneId: int; e: Event;
                      editorLayout: EditorLayout; hit: HitResult;
                      activate: bool): bool =
  let node = app.editorTree.findPaneNode(paneId)
  if node == nil:
    return false
  let idx = app.bufferIndexById(node.pane.activeBufferId)
  if idx < 0:
    return false
  if activate:
    if paneId != app.activePaneId:
      app.focusPane(paneId)
    app.focus = afEditor
  let b = app.buffers[idx]
  if b.mdPreview != nil:
    discard b.mdPreview.handleMouse(e)
    return true
  if b.diffPath.len > 0 and b.diffView != nil:
    let handled = b.diffView.handleMouse(e)
    if activate and handled:
      app.focus = afEditor
    return handled
  if b.isImage:
    return activate
  let focused = (paneId == app.activePaneId and app.focus == afEditor) or
                e.kind == MouseWheelEvent
  let handled = app.handleEditorInput(paneId, e, editorLayout, focused)
  return handled or activate

proc updateTabDragInteraction(app: App;
                             active: ptr ActiveInteraction;
                             e: Event; editorLayout: EditorLayout) =
  if active.tabId.len == 0:
    return
  let sourceBar = app.ensurePaneTabBar(active.paneId)
  if active.dropIndex < 0 and sourceBar.draggingTabId.len == 0 and
     e.kind == MouseUpEvent:
    return
  var dragging = sourceBar.draggingTabId.len > 0
  if not dragging:
    if e.kind != MouseMoveEvent:
      return
    if abs(e.x - active.startPos.x) < 4 and abs(e.y - active.startPos.y) < 4:
      return
    if not sourceBar.startTabDrag(active.tabId):
      return
    dragging = true
  let target = app.tabDropTargetAt(editorLayout, e.x, e.y, active.paneId)
  var targetPaneId = target.paneId
  var targetDropIndex = target.dropIndex
  if targetPaneId >= 0:
    let targetBar = app.ensurePaneTabBar(targetPaneId)
    let inTargetTabs = app.paneTabsBounds(editorLayout, targetPaneId).contains(
      point(e.x, e.y))
    if inTargetTabs:
      discard targetBar.autoScrollForDrag(e.x)
      if targetBar.tabsDirty:
        targetBar.updateLayout(app.uiFont)
      if targetPaneId == active.paneId:
        targetDropIndex = targetBar.updateTabDrag(e.x)
      else:
        targetDropIndex = targetBar.insertionIndexAt(e.x)
    else:
      if targetBar.tabsDirty:
        targetBar.updateLayout(app.uiFont)
      targetDropIndex = targetBar.tabs.len
    targetBar.dropIndex = targetDropIndex
    targetBar.tabsDirty = true
  for paneId, bar in app.paneTabBars:
    if paneId != targetPaneId:
      if bar.dropIndex != -1:
        bar.dropIndex = -1
        bar.tabsDirty = true
  active.targetPaneId = targetPaneId
  active.dropIndex = targetDropIndex
  if e.kind == MouseUpEvent:
    discard app.finishTabDrag(active.paneId, active.tabId,
                              active.targetPaneId, active.dropIndex)

proc updateActiveInteraction(app: App; e: Event; layout: AppLayout;
                             editorLayout: EditorLayout) =
  let active = addr app.interaction.active
  case active.kind
  of ikResizeSidebar:
    let delta = e.x - active.startPos.x
    app.sidebarWidth = clamp(active.startValue + delta, MinSidebarWidth,
                             max(MinSidebarWidth, app.width - MinEditorWidthForSidebar))
  of ikResizeRightPanel:
    let delta = active.startPos.x - e.x
    const minEditorWidth = 400
    let maxPanelWidth = max(200, app.width - minEditorWidth)
    app.aiPanelWidth = clamp(active.startValue + delta, 200, maxPanelWidth)
  of ikResizeTerminal:
    let delta = active.startPos.y - e.y
    app.terminalHeight = clamp(active.startValue + delta,
                               TerminalMinHeight, TerminalMaxHeight)
  of ikResizeSplit:
    if active.splitIndex >= 0 and active.splitIndex < editorLayout.splits.len:
      editorLayout.splits[active.splitIndex].resizeSplit(e.x, e.y)
  of ikEditorSelect, ikEditorScrollbar:
    if active.ownerId == "terminal" and app.bottomPanelTab == "vterm":
      discard app.handleTerminalInput(e, layout)
    elif active.ownerId == "terminal":
      let bounds = terminalContentBounds(layout)
      let focused = app.focus == afTerminal
      let immediate = app.term.handleInput(e, bounds, focused)
      app.terminalInputActive = true
      app.terminalInputEvent = e
      app.terminalInputBounds = bounds
      app.terminalInputImmediate = immediate
    elif active.paneId >= 0:
      discard app.routeEditorMouse(active.paneId, e, editorLayout,
                                   HitResult(valid: false), activate = false)
  of ikWidgetDrag:
    let node = findNodeById(app.rootNode, active.ownerId)
    if node != nil:
      discard bubbleMouse(node, e, mouseKind(e))
  of ikTabDrag:
    app.updateTabDragInteraction(active, e, editorLayout)
  of ikNone:
    discard

proc handleOverlayInput(app: App; e: Event; layout: AppLayout): bool =
  ## Overlays are stacked by visual priority (topmost first). They are managed
  ## here, not duplicated in the node tree.
  if app.remoteDialog != nil and app.remoteDialog.isVisible and
     app.remoteDialog.handleInput(e): return true
  if app.inputDialog != nil and app.inputDialog.isVisible and
     app.inputDialog.handleInput(e): return true
  if app.modelSelectDialog != nil and app.modelSelectDialog.isVisible and
     app.modelSelectDialog.handleInput(e): return true
  if app.dialogManager != nil and app.dialogManager.isModalActive() and
     app.dialogManager.handleInput(e): return true
  if app.branchMenu != nil and app.branchMenu.isVisible and
     app.branchMenu.handleInput(e): return true
  if app.lspMenu != nil and app.lspMenu.isVisible and
     app.lspMenu.handleInput(e): return true
  if app.contextMenu != nil and app.contextMenu.isVisible and
     app.contextMenu.handleInput(e): return true
  if app.commandPalette != nil and app.commandPalette.isVisible and
     app.commandPalette.handleInput(e): return true
  if app.locationPicker != nil and app.locationPicker.isVisible and
     app.locationPicker.handleInput(e): return true
  if app.themeSelector != nil and app.themeSelector.isVisible and
     app.themeSelector.handleInput(e): return true
  false

proc handleHoverEffects(app: App; e: Event; layout: AppLayout;
                        editorLayout: EditorLayout; hit: HitResult) =
  let editorBounds = app.paneEditorBounds(editorLayout, app.activePaneId)
  if not editorBounds.contains(point(e.x, e.y)):
    if app.lspThread != nil: app.lspThread.cancelHover()
    app.clearHoverState()
  if app.tooltip.visible and
     (abs(e.x - app.hoverMouseX) > 10 or abs(e.y - app.hoverMouseY) > 10):
    app.tooltip.hideTooltip()
    if app.lspThread != nil: app.lspThread.cancelHover()
    app.clearHoverState(clearPending = false)
  let statusBounds = layout.status
  app.statusBar.hoverRightIndex = rightSectionIndexAt(app, statusBounds, e.x, e.y)
  if app.statusBar.hoverRightIndex >= 0 and app.tooltip.visible:
    app.tooltip.hideTooltip()

proc sendProblemMessagesToAgent(app: App, entries: seq[DiagnosticEntry]) =
  let prompt = formatDiagnosticsPrompt(entries)
  if prompt.len == 0: return
  app.aiPanelVisible = true
  app.focus = afAiPanel
  app.aiPanel.focused = true
  app.aiPanel.inputText = prompt
  app.aiPanel.cursorPos = prompt.len
  app.aiPanel.selectionStart = prompt.len
  app.aiPanel.selectionEnd = prompt.len
  app.aiPanel.sendCurrentMessage()
  if app.tooltip.visible: app.tooltip.hideTooltip()

proc handleContextMenuAt*(app: App; layout: AppLayout;
                          editorLayout: EditorLayout; e: Event): bool =
  let sidebarBounds = layout.sidebar
  let editorBounds = app.paneEditorBounds(editorLayout, app.activePaneId)
  let termH = if app.showTerminal: app.terminalHeight else: 0
  result = false
  if e.button == RightButton:
    let diagBounds = terminalContentBounds(layout)
    if app.showTerminal and app.bottomPanelTab == "problems" and
       diagBounds.contains(point(e.x, e.y)):
      let selected = app.diagPanel.entryAt(e.x, e.y, diagBounds)
      let allMessages = app.diagPanel.allEntries()
      let hasSelected = selected.found
      let hasAll = allMessages.len > 0
      app.contextMenu.clear()
      app.contextMenu.addItem("copySelectedMessage", "Copy Selected Message",
        proc() =
          if hasSelected:
            putClipboardText(selected.entry.message)
            app.pushClipboardHistory(selected.entry.message),
        enabled = hasSelected)
      app.contextMenu.addItem("copyAllMessages", "Copy All Messages",
        proc() =
          var texts: seq[string] = @[]
          for entry in allMessages:
            texts.add(entry.message)
          if texts.len > 0:
            let text = texts.join("\n")
            putClipboardText(text)
            app.pushClipboardHistory(text),
        enabled = hasAll)
      app.contextMenu.addSeparator()
      app.contextMenu.addItem("sendSelectedMessageToAgent", "Send Selected Message to Agent",
        proc() =
          if hasSelected:
            app.sendProblemMessagesToAgent(@[selected.entry]),
        enabled = hasSelected)
      app.contextMenu.addItem("sendAllMessagesToAgent", "Send All Messages to Agent",
        proc() = app.sendProblemMessagesToAgent(allMessages),
        enabled = hasAll)
      app.contextMenu.showAt(e.x, e.y, app.width, app.height)
      return true
    if app.showTerminal and app.bottomPanelTab == "vterm" and
       terminalContentBounds(layout).contains(point(e.x, e.y)):
      let hasSel = app.vterm.hasSelection()
      let canCopyPaste = app.vterm.isRunning()
      app.contextMenu.clear()
      app.contextMenu.addItem("vterm.copy", "Copy",
        proc() = app.vterm.copySelection(), enabled = hasSel)
      app.contextMenu.addItem("vterm.paste", "Paste",
        proc() = app.vterm.paste(), enabled = canCopyPaste)
      app.contextMenu.addSeparator()
      app.contextMenu.addItem("vterm.clearScrollback", "Clear Scrollback",
        proc() = app.vterm.clearScrollback())
      app.contextMenu.addItem("vterm.restart", "Restart Shell",
        proc() = app.vterm.restart(app.term.cwd))
      app.contextMenu.showAt(e.x, e.y, app.width, app.height)
      return true
    for entry in editorLayout.panes:
      let tabsBounds = app.paneTabsBounds(editorLayout, entry.paneId)
      if tabsBounds.contains(point(e.x, e.y)):
        let bar = app.ensurePaneTabBar(entry.paneId)
        if bar.tabsDirty:
          bar.updateLayout(app.uiFont)
        let tabHit = bar.hitTest(point(e.x, e.y))
        if tabHit.kind in {thTab, thClose} and tabHit.tabId.len > 0:
          let paneId = entry.paneId
          let tabId = tabHit.tabId
          let pinned = bar.isTabPinned(tabId)
          app.contextMenu.clear()
          app.contextMenu.addItem("close", "Close", proc() =
            try:
              app.requestCloseBuffer(app.bufferIndexById(parseInt(tabId)))
            except ValueError:
              discard)
          app.contextMenu.addItem("closeOthers", "Close Others", proc() =
            app.closeOtherTabsInPane(paneId, tabId))
          app.contextMenu.addItem("closeRight", "Close to the Right", proc() =
            app.closeTabsRightOf(paneId, tabId))
          app.contextMenu.addItem("closeSaved", "Close Saved", proc() =
            app.closeSavedTabsInPane(paneId, tabId))
          app.contextMenu.addItem("closeAll", "Close All", proc() =
            app.closeAllTabsInPane(paneId, tabId))
          app.contextMenu.addSeparator()
          if pinned:
            app.contextMenu.addItem("unpin", "Unpin Tab", proc() =
              discard app.setTabPinnedById(tabId, false))
          else:
            app.contextMenu.addItem("pin", "Pin Tab", proc() =
              discard app.setTabPinnedById(tabId, true))
          app.contextMenu.addSeparator()
          app.contextMenu.addItem("moveLeft", "Move Tab Left", proc() =
            let b = app.ensurePaneTabBar(paneId)
            if b.moveTabLeft(tabId):
              app.syncPaneOrderFromTabBar(paneId))
          app.contextMenu.addItem("moveRight", "Move Tab Right", proc() =
            let b = app.ensurePaneTabBar(paneId)
            if b.moveTabRight(tabId):
              app.syncPaneOrderFromTabBar(paneId))
          var tabBufIdx = -1
          try: tabBufIdx = app.bufferIndexById(parseInt(tabId))
          except ValueError: discard
          if app.isMarkdownBuffer(tabBufIdx):
            let capturedIdx = tabBufIdx
            app.contextMenu.addSeparator()
            app.contextMenu.addItem("md_preview", "Open Preview", proc() =
              app.openMarkdownPreviewFor(capturedIdx, false))
            app.contextMenu.addItem("md_preview_side", "Open Preview to the Side", proc() =
              app.openMarkdownPreviewFor(capturedIdx, true))
          app.contextMenu.showAt(e.x, e.y, app.width, app.height)
          return true
    let inExplorer = app.sidebarVisible and not app.showSearchPanel and not app.showGitPanel and not app.showDebugPanel and not app.showOutlinePanel and
                     e.x < editorBounds.x and e.y >= TopBarHeight and e.y < app.height - StatusHeight - termH
    if inExplorer:
      let node = app.fileExplorer.nodeAt(e.x, e.y, sidebarBounds)
      var callbacks = ExplorerMenuCallbacks()
      callbacks.onOpenFile = proc(path: string) =
        if fileExists(path): discard app.openBuffer(path)
      callbacks.onReveal = proc(path: string) =
        try:
          when defined(macosx):
            discard startProcess("/usr/bin/open", args = ["-R", path], options = {poUsePath})
          else:
            discard startProcess("/usr/bin/open", args = [path], options = {poUsePath})
        except CatchableError: discard
      callbacks.onCopyPath = proc(path: string) =
        putClipboardText(path)
        app.pushClipboardHistory(path)
      callbacks.onCopyRelativePath = proc(path: string) =
        let rel = relativePath(path, app.fileExplorer.rootPath)
        putClipboardText(rel)
        app.pushClipboardHistory(rel)
      callbacks.onNewFile = proc(dir: string) =
        app.inputDialog.title = "New File"
        app.inputDialog.prompt = "Enter file name:"
        app.inputDialog.text = ""
        app.inputDialog.centerOnScreen(app.width, app.height)
        app.inputDialog.onResult = proc(confirmed: bool, text: string) =
          if confirmed and text.len > 0:
            let newPath = dir / text
            try:
              writeFile(newPath, "")
              app.fileExplorer.refresh()
              discard app.openBuffer(newPath)
            except CatchableError as err:
              discard app.notificationManager.error("Failed to create file: " & err.msg)
        app.inputDialog.show()
      callbacks.onNewFolder = proc(dir: string) =
        app.inputDialog.title = "New Folder"
        app.inputDialog.prompt = "Enter folder name:"
        app.inputDialog.text = ""
        app.inputDialog.centerOnScreen(app.width, app.height)
        app.inputDialog.onResult = proc(confirmed: bool, text: string) =
          if confirmed and text.len > 0:
            let newPath = dir / text
            try:
              createDir(newPath)
              app.fileExplorer.refresh()
            except CatchableError as err:
              discard app.notificationManager.error("Failed to create folder: " & err.msg)
        app.inputDialog.show()
      callbacks.onRefresh = proc() = app.fileExplorer.refresh()
      callbacks.onCollapseAll = proc() = app.fileExplorer.collapseAll()
      callbacks.onPaste = proc(dir: string) =
        let clip = getClipboardText()
        if clip.len > 0 and fileExists(clip):
          let dest = dir / clip.extractFilename
          try:
            copyFile(clip, dest)
            app.fileExplorer.refresh()
          except CatchableError as err:
            discard app.notificationManager.error("Failed to paste: " & err.msg)
      callbacks.onRenameFile = proc(path: string) =
        app.inputDialog.title = "Rename File"
        app.inputDialog.prompt = "Enter new name:"
        app.inputDialog.text = path.extractFilename
        app.inputDialog.centerOnScreen(app.width, app.height)
        app.inputDialog.onResult = proc(confirmed: bool, text: string) =
          if confirmed and text.len > 0 and text != path.extractFilename:
            let newPath = path.parentDir / text
            try:
              moveFile(path, newPath)
              for i, b in app.buffers:
                if b.path == path:
                  app.buffers[i].path = newPath
                  app.updateBufferTab(i)
              app.fileExplorer.refresh()
            except CatchableError as err:
              discard app.notificationManager.error("Failed to rename: " & err.msg)
        app.inputDialog.show()
      callbacks.onRenameFolder = proc(path: string) =
        app.inputDialog.title = "Rename Folder"
        app.inputDialog.prompt = "Enter new name:"
        app.inputDialog.text = path.extractFilename
        app.inputDialog.centerOnScreen(app.width, app.height)
        app.inputDialog.onResult = proc(confirmed: bool, text: string) =
          if confirmed and text.len > 0 and text != path.extractFilename:
            let newPath = path.parentDir / text
            try:
              moveDir(path, newPath)
              for i, b in app.buffers:
                if pathStartsWith(b.path, path):
                  app.buffers[i].path = newPath / b.path.replace('\\', '/').relativePath(path.replace('\\', '/'))
              app.fileExplorer.refresh()
            except CatchableError as err:
              discard app.notificationManager.error("Failed to rename: " & err.msg)
        app.inputDialog.show()
      callbacks.onDeleteFile = proc(path: string) =
        let dlg = newOkCancelDialog("Delete File", "Are you sure you want to delete " & path.extractFilename & "?", app.uiFont, proc(res: DialogResult) =
          if res == drOk:
            try:
              removeFile(path)
              for i in countdown(app.buffers.high, 0):
                if app.buffers[i].path == path:
                  app.closeBuffer(i)
              app.fileExplorer.refresh()
            except CatchableError as err:
              discard app.notificationManager.error("Failed to delete: " & err.msg)
        )
        dlg.centerOnScreen(app.width, app.height)
        app.dialogManager.show(dlg)
      callbacks.onDeleteFolder = proc(path: string) =
        let dlg = newOkCancelDialog("Delete Folder", "Are you sure you want to delete " & path.extractFilename & "?", app.uiFont, proc(res: DialogResult) =
          if res == drOk:
            try:
              removeDir(path)
              for i in countdown(app.buffers.high, 0):
                if pathStartsWith(app.buffers[i].path, path):
                  app.closeBuffer(i)
              app.fileExplorer.refresh()
            except CatchableError as err:
              discard app.notificationManager.error("Failed to delete: " & err.msg)
        )
        dlg.centerOnScreen(app.width, app.height)
        app.dialogManager.show(dlg)
      buildExplorerContextMenu(app.contextMenu, node, app.fileExplorer.rootPath, app.width, app.height, app.uiFont, callbacks)
      app.contextMenu.showAt(e.x, e.y, app.width, app.height)
      result = true
    elif app.sidebarVisible and app.showGitPanel and sidebarBounds.contains(point(e.x, e.y)):
      let (filePath, isStaged) = app.gitPanel.fileAt(e.x, e.y, sidebarBounds)
      if filePath.len > 0:
        app.contextMenu.clear()
        let fullPath = app.gitPanel.currentPath / filePath
        app.contextMenu.addItem("open", "Open File", proc() =
          if fileExists(fullPath): discard app.openBuffer(fullPath))
        app.contextMenu.addSeparator()
        if isStaged:
          app.contextMenu.addItem("unstage", "Unstage", proc() =
            discard app.gitPanel.unstageFile(filePath))
        else:
          app.contextMenu.addItem("stage", "Stage", proc() =
            discard app.gitPanel.stageFile(filePath))
        app.contextMenu.addItem("discard", "Discard Changes", proc() =
          discard app.gitPanel.discardChanges(filePath))
        app.contextMenu.addSeparator()
        app.contextMenu.addItem("ignore", "Add to .gitignore", proc() =
          discard app.gitPanel.addToGitignore(filePath))
        app.contextMenu.showAt(e.x, e.y)
        result = true
    elif app.aiPanelVisible and layout.rightPanel.contains(point(e.x, e.y)):
      let panel = app.aiPanel
      let messagesBounds = panel.messagesAreaBounds(layout.rightPanel)
      let fieldBounds = panel.inputFieldBounds(layout.rightPanel)
      if messagesBounds.contains(point(e.x, e.y)):
        app.contextMenu.clear()
        let clickedIdx = panel.messageIndexAt(e.y, app.uiFont, layout.rightPanel)
        if clickedIdx >= 0:
          app.contextMenu.addItem("copy", "Copy Message", proc() =
            discard panel.copyMessageAt(clickedIdx))
        app.contextMenu.addItem("copyLast", "Copy Last Message", proc() =
          discard panel.copyLastAssistantMessage())
        app.contextMenu.addSeparator()
        app.contextMenu.addItem("clear", "Clear Conversation", proc() =
          let dlg = newConfirmDialog("Clear Conversation",
            "Clear all messages in this conversation? This cannot be undone.",
            app.uiFont, proc(res: DialogResult) =
              if res == drYes:
                panel.clearChat()
                if panel.onNewSession != nil:
                  panel.onNewSession())
          # Keep a destructive clear off Enter/default: Cancel is default.
          for i in 0 ..< dlg.buttons.len:
            dlg.buttons[i].isDefault = (dlg.buttons[i].result == drCancel)
          dlg.centerOnScreen(app.width, app.height)
          app.dialogManager.show(dlg))
        app.contextMenu.showAt(e.x, e.y)
        result = true
      elif fieldBounds.contains(point(e.x, e.y)):
        app.focus = afAiPanel
        panel.prepareInputContextClick(layout.rightPanel, e.x, e.y)
        app.contextMenu.clear()
        if panel.hasInputSelection():
          app.contextMenu.addItem("cut", "Cut", proc() =
            discard panel.cutInputSelection())
          app.contextMenu.addItem("copy", "Copy", proc() =
            discard panel.copyInputSelection())
          app.contextMenu.addSeparator()
        app.contextMenu.addItem("paste", "Paste", proc() =
          discard panel.pasteInputFromClipboard())
        if panel.inputText.len > 0:
          app.contextMenu.addItem("selectAll", "Select All", proc() =
            panel.selectAllInput())
        app.contextMenu.showAt(e.x, e.y, app.width, app.height)
        result = true
    elif app.currentBuffer >= 0 and app.paneEditorBounds(editorLayout, app.activePaneId).contains(point(e.x, e.y)):
      let b = app.buffers[app.currentBuffer]
      let isDiff = b.diffPath.len > 0 and b.diffView != nil
      if b.mdPreview != nil:
        app.contextMenu.clear()
        app.contextMenu.addItem("md_back_source", "Back to Source Editor", proc() =
          app.focusSourceFromPreview())
        app.contextMenu.addItem("md_close_preview", "Close Preview", proc() =
          app.requestCloseBuffer(app.currentBuffer))
        app.contextMenu.showAt(e.x, e.y, app.width, app.height)
      elif b.isImage or isDiff:
        # Diff and image buffers keep the minimal clipboard menu.
        app.contextMenu.clear()
        let hasSelection = b.ed.getSelectedText().len > 0
        if hasSelection:
          app.contextMenu.addItem("cut", "Cut", proc() =
            app.commands.exec("edit.cut"))
          app.contextMenu.addItem("copy", "Copy", proc() =
            app.commands.exec("edit.copy"))
        app.contextMenu.addItem("paste", "Paste", proc() =
          app.commands.exec("edit.paste"))
        if hasSelection or getClipboardText().len > 0:
          app.contextMenu.showAt(e.x, e.y)
      else:
        let ed = addr app.buffers[app.currentBuffer].ed
        var state = EditorMenuState()
        state.hasSelection = ed[].getSelectedText().len > 0
        state.hasClipboard = getClipboardText().len > 0
        state.canUndo = ed[].hasUndo
        state.canRedo = ed[].hasRedo
        state.editable = not b.readOnly
        state.canSelectAll = ed[].len > 0
        state.canFindSelection = state.hasSelection
        state.canGoToDefinition =
          app.lspThread != nil and app.lspThread.isReady.load(moAcquire) and
          b.path.len > 0 and
          app.lspServerForLanguage(languageIdFor(b.path)).len > 0
        var actions = EditorMenuActions()
        actions.undo = proc() = app.commands.exec("edit.undo")
        actions.redo = proc() = app.commands.exec("edit.redo")
        actions.cut = proc() = app.commands.exec("edit.cut")
        actions.copy = proc() = app.commands.exec("edit.copy")
        actions.paste = proc() = app.commands.exec("edit.paste")
        actions.selectAll = proc() = app.commands.exec("edit.selectAll")
        actions.toggleComment = proc() = app.commands.exec("edit.toggleComment")
        actions.findSelection = proc() = app.commands.exec("search.find")
        actions.goToDefinition = proc() = app.commands.exec("editor.gotoDefinition")
        populateEditorContextMenu(app.contextMenu, state, actions)
        if app.isMarkdownBuffer(app.currentBuffer):
          app.contextMenu.addSeparator()
          app.contextMenu.addItem("md_preview", "Open Preview", proc() =
            app.openMarkdownPreview(false))
          app.contextMenu.addItem("md_preview_side", "Open Preview to the Side", proc() =
            app.openMarkdownPreview(true))
        app.contextMenu.showAt(e.x, e.y, app.width, app.height)
      result = true
  return result

proc handleMouseDown(app: App; e: Event; layout: AppLayout;
                     editorLayout: EditorLayout): bool =
  app.comp.dismiss()
  if app.tooltip.visible:
    app.tooltip.hideTooltip()
  if app.lspThread != nil:
    app.lspThread.cancelHover()
  app.clearHoverState()

  let hit = app.hitTestAt(layout, editorLayout, e.x, e.y)
  var handled = false
  if hit.valid and hit.node != nil:
    let node = hit.node
    if node.id == "terminal":
      app.focus = afTerminal
      handled = app.handleTerminalInput(e, layout)
      if handled and e.button == LeftButton:
        discard app.interaction.beginInteraction(
          ikEditorSelect, "terminal", e.button, point(e.x, e.y),
          curIbeam)
    elif node.role == nrEditor and node.id.startsWith("editor-"):
      let paneId = hit.target.paneId
      if paneId >= 0:
        handled = app.routeEditorMouse(paneId, e, editorLayout, hit, activate = true)
        let pnode = app.editorTree.findPaneNode(paneId)
        let idx = if pnode == nil: -1 else: app.bufferIndexById(pnode.pane.activeBufferId)
        if handled and e.button == LeftButton and idx >= 0 and idx < app.buffers.len and
           app.buffers[idx].diffPath.len == 0 and not app.buffers[idx].isImage and
           app.buffers[idx].mdPreview == nil and
           hit.target.kind in {hkEditorText, hkEditorGutter, hkEditorLineNumber,
                               hkEditorSelectionHandle, hkEditorScrollbar,
                               hkEditorControl}:
          let kind = if hit.target.kind == hkEditorScrollbar:
            ikEditorScrollbar else: ikEditorSelect
          discard app.interaction.beginInteraction(
            kind, "editor-" & $paneId, e.button, point(e.x, e.y),
            hit.target.cursor, paneId = paneId)
        elif handled and e.button == LeftButton and idx >= 0 and idx < app.buffers.len and
             app.buffers[idx].diffPath.len > 0 and hit.target.kind == hkEditorText:
          discard app.interaction.beginInteraction(
            ikEditorSelect, "editor-" & $paneId, e.button, point(e.x, e.y),
            hit.target.cursor, paneId = paneId)
    else:
      handled = dispatchToHit(hit, e)
      if node.id == "fileExplorer" and app.fileExplorer.isDraggingScrollbar():
        discard app.interaction.beginInteraction(
          ikWidgetDrag, "fileExplorer", e.button, point(e.x, e.y), curDefault)
        handled = true

  if e.button == RightButton and not app.contextMenu.isVisible:
    if app.handleContextMenuAt(layout, editorLayout, e):
      handled = true
  if handled:
    discard app.interaction.consume()
  handled

proc handleMouseMove(app: App; e: Event; layout: AppLayout;
                     editorLayout: EditorLayout): bool =
  let hit = app.hitTestAt(layout, editorLayout, e.x, e.y)
  var handled = false
  if hit.valid and hit.node != nil:
    let node = hit.node
    if node.id == "terminal":
      handled = app.handleTerminalInput(e, layout)
    elif node.role == nrEditor and node.id.startsWith("editor-"):
      let paneId = hit.target.paneId
      if paneId >= 0:
        let pnode = app.editorTree.findPaneNode(paneId)
        let idx = if pnode == nil: -1 else: app.bufferIndexById(pnode.pane.activeBufferId)
        if idx >= 0:
          if app.buffers[idx].mdPreview != nil:
            handled = app.buffers[idx].mdPreview.handleMouse(e)
          elif app.buffers[idx].diffPath.len > 0 and app.buffers[idx].diffView != nil:
            handled = app.buffers[idx].diffView.handleMouse(e)
          elif not app.buffers[idx].isImage and paneId == app.activePaneId:
            handled = app.handleEditorInput(paneId, e, editorLayout,
                                            app.focus == afEditor)
    else:
      handled = dispatchToHit(hit, e)
  app.handleHoverEffects(e, layout, editorLayout, hit)
  if handled:
    discard app.interaction.consume()
  handled

proc handleMouseUp(app: App; e: Event; layout: AppLayout;
                   editorLayout: EditorLayout): bool =
  let hit = app.hitTestAt(layout, editorLayout, e.x, e.y)
  var handled = false
  if hit.valid and hit.node != nil:
    let node = hit.node
    if node.id == "terminal":
      handled = app.handleTerminalInput(e, layout)
    elif node.role == nrEditor and node.id.startsWith("editor-"):
      let paneId = hit.target.paneId
      if paneId >= 0:
        let pnode = app.editorTree.findPaneNode(paneId)
        let idx = if pnode == nil: -1 else: app.bufferIndexById(pnode.pane.activeBufferId)
        if idx >= 0 and app.buffers[idx].mdPreview != nil:
          handled = app.buffers[idx].mdPreview.handleMouse(e)
        elif paneId == app.activePaneId:
          if idx >= 0 and app.buffers[idx].diffPath.len > 0 and app.buffers[idx].diffView != nil:
            handled = app.buffers[idx].diffView.handleMouse(e)
          elif idx >= 0 and not app.buffers[idx].isImage:
            handled = app.handleEditorInput(paneId, e, editorLayout,
                                            app.focus == afEditor)
    else:
      handled = dispatchToHit(hit, e)
  if handled:
    discard app.interaction.consume()
  handled

proc handleMouseWheel(app: App; e: Event; layout: AppLayout;
                      editorLayout: EditorLayout): bool =
  let hit = app.hitTestAt(layout, editorLayout, app.mouseX, app.mouseY)
  if not hit.valid or hit.node == nil:
    return false
  let node = hit.node
  var handled = false
  if node.id == "terminal":
    handled = app.handleTerminalInput(e, layout)
  elif node.role == nrEditor and node.id.startsWith("editor-"):
    let paneId = hit.target.paneId
    if paneId >= 0:
      handled = app.routeEditorMouse(paneId, e, editorLayout, hit, activate = false)
  else:
    handled = dispatchToHit(hit, e)
  if handled:
    discard app.interaction.consume()
  handled

proc handleKeyDown(app: App; e: Event; layout: AppLayout;
                   editorLayout: EditorLayout): bool =
  let sidebarBounds = layout.sidebar
  if app.screen == asWelcome and app.welcomeScreen.handleInput(e):
    return true
  if app.focus == afEditor and app.currentBuffer >= 0 and
     app.currentBuffer < app.buffers.len and app.comp.active and
     app.comp.handleKey(e, app.buffers[app.currentBuffer].ed):
    return true
  case app.focus
  of afSearch:
    if app.searchPanel.isVisible:
      let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
      if app.searchPanel.handleInput(ed, e):
        if app.searchPanel.inline and not app.searchPanel.isVisible:
          app.focus = afEditor
        return true
  of afFiles:
    if app.sidebarVisible and not app.showGitPanel and
       not app.showSearchPanel and not app.showDebugPanel and not app.showOutlinePanel and
       app.fileExplorer.handleInput(e, sidebarBounds):
      return true
  of afOutline:
    if app.sidebarVisible and app.showOutlinePanel and app.outlinePanel.handleKey(e):
      return true
  of afGit:
    if app.sidebarVisible and app.showGitPanel and app.gitPanel.handleInput(e):
      return true
  of afDebug:
    if app.sidebarVisible and app.showDebugPanel and app.debugSidebar.handleInput(e):
      return true
  of afAiPanel:
    if app.aiPanelVisible and app.aiPanel.handleKey(e):
      return true
  of afDebugPanel:
    if app.bottomPanelTab == "debug" and app.debugPanel.handleKey(e):
      return true
  else:
    discard
  if app.focus == afTerminal and app.showTerminal and
     app.bottomPanelTab == "vterm":
    if app.handleTerminalInput(e, layout):
      return true
    if not (GuiPressed in e.mods) and
       not (CtrlPressed in e.mods and AltPressed in e.mods):
      return true
  # Editor edit commands must only act on the editor. When another panel has
  # focus (e.g. the AI composer), editing chords are consumed by that panel or
  # ignored instead of mutating the active buffer.
  let cmdId = app.commands.commandIdFor(e)
  if cmdId.len > 0:
    if not (cmdId.startsWith("edit.") and app.focus != afEditor):
      app.commands.exec(cmdId)
      return true
  if e.key == KeyEsc:
    if app.searchPanel.isVisible:
      let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
      app.searchPanel.hide(ed)
      app.focus = afEditor
      return true
    elif app.aiPanelVisible:
      app.aiPanelVisible = false
      if app.focus == afAiPanel:
        app.focus = afEditor
      return true
    elif app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len and
         app.buffers[app.currentBuffer].mdPreview != nil:
      app.focusSourceFromPreview()
      return true
    elif app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len and
         app.buffers[app.currentBuffer].diffPath.len > 0:
      app.closeBuffer(app.currentBuffer)
      app.focus = afEditor
      return true
    if app.tooltip.visible:
      app.tooltip.hideTooltip()
  if app.focus == afEditor and app.currentBuffer >= 0 and
     app.currentBuffer < app.buffers.len:
    let b = app.buffers[app.currentBuffer]
    if b.mdPreview != nil:
      return b.mdPreview.handleKey(e)
    elif b.diffPath.len == 0 and not b.isImage:
      return app.handleEditorInput(app.activePaneId, e, editorLayout, true)
  elif app.focus == afTerminal and app.showTerminal and
       app.bottomPanelTab notin ["problems", "debug"]:
    return app.handleTerminalInput(e, layout)
  false

proc handleTextInput(app: App; e: Event; layout: AppLayout;
                     editorLayout: EditorLayout): bool =
  case app.focus
  of afSearch:
    if app.searchPanel.isVisible:
      let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
      if app.searchPanel.handleInput(ed, e):
        return true
  of afGit:
    if app.showGitPanel and app.gitPanel.handleTextInput(e):
      return true
  of afDebug:
    if app.showDebugPanel and app.debugSidebar.handleInput(e):
      return true
  of afDebugPanel:
    if app.bottomPanelTab == "debug" and app.debugPanel.handleTextInput(e):
      return true
  of afAiPanel:
    if app.aiPanelVisible and app.aiPanel.handleTextInput(e):
      return true
  else:
    discard
  if app.focus == afEditor and app.currentBuffer >= 0 and
     app.currentBuffer < app.buffers.len:
    let b = app.buffers[app.currentBuffer]
    if b.diffPath.len == 0 and not b.isImage and b.mdPreview == nil:
      return app.handleEditorInput(app.activePaneId, e, editorLayout, true)
  elif app.focus == afTerminal and app.showTerminal and
       app.bottomPanelTab notin ["problems", "debug"]:
    return app.handleTerminalInput(e, layout)
  false

proc resetNodeHover(node: Node) =
  if node == nil or node.onMouseMove == nil:
    return
  discard node.onMouseMove(node, Event(kind: MouseMoveEvent,
                                       x: -100000, y: -100000))

proc clearHoverTarget(ctl: InteractionController) =
  if ctl.hover.hit.node != nil and ctl.hover.hit.node.onMouseMove != nil and
     ctl.hover.hit.valid:
    resetNodeHover(ctl.hover.hit.node)
  let empty = HitResult(valid: false, point: point(ctl.pointer.pos.x, ctl.pointer.pos.y),
    target: HitTarget(kind: hkEmpty, paneId: -1, cursor: curDefault,
                      interactive: false))
  ctl.setHover(empty, false)

proc updateHoverAndCursor*(app: App; layout: AppLayout;
                           editorLayout: EditorLayout) =
  let ctl = app.interaction
  if ctl.hasActive:
    clearHoverTarget(ctl)
    app.syncCursor(HitResult(valid: false, point: point(app.mouseX, app.mouseY),
      target: HitTarget(kind: hkEmpty, paneId: -1, cursor: curDefault,
                        interactive: false)))
    return
  if not ctl.pointer.insideWindow:
    clearHoverTarget(ctl)
    app.syncCursor(HitResult(valid: false, point: point(app.mouseX, app.mouseY),
      target: HitTarget(kind: hkEmpty, paneId: -1, cursor: curDefault,
                        interactive: false)))
    return
  let hit = app.hitTestAt(layout, editorLayout, app.mouseX, app.mouseY)
  let prevId = if ctl.hover.hit.valid: ctl.hover.hit.target.nodeId else: ""
  let nextId = if hit.valid: hit.target.nodeId else: ""
  if prevId.len > 0 and prevId != nextId:
    resetNodeHover(ctl.hover.hit.node)
  ctl.setHover(hit, hit.valid)
  if not hit.valid or not hit.target.nodeId.startsWith("tabBar-"):
    for _, bar in app.paneTabBars:
      bar.hoverCloseTabIndex = -1
      bar.hoverScrollButton = 0
  app.syncCursor(hit)

proc dispatchInputEvent*(app: App; e: Event; layout: AppLayout;
                         editorLayout: EditorLayout): bool =
  ## Single authoritative input entry point. Returns true when the app should
  ## quit. Pointer, keyboard, scroll and window events all pass through here.
  ##
  ## Priority (highest first):
  ##   1. window lifecycle (quit/close/resize/focus gain/loss)
  ##   2. modal dialogs and visible overlays
  ##   3. captured active interaction (pointer move/up, Escape cancellation)
  ##   4. hit-tested pointer/wheel target
  ##   5. focused keyboard/text target, global commands, Escape fallbacks
  let ctl = app.interaction
  ctl.lastEvent = e
  ctl.consumed = false
  app.editorInputActive = false
  app.terminalInputActive = false

  case e.kind
  of QuitEvent, WindowCloseEvent:
    app.cancelActiveInteraction()
    ctl.consumed = true
    return app.requestQuitConfirmation()
  of WindowResizeEvent, WindowMetricsEvent:
    if e.x > 0 and e.y > 0:
      app.width = e.x
      app.height = e.y
    ctl.consumed = true
    return false
  of WindowFocusLostEvent:
    app.cancelActiveInteraction()
    if app.inputDialog != nil:
      app.inputDialog.cancelPointerInteraction()
    clearHoverTarget(ctl)
    discard ctl.cancelPointerState()
    ctl.pointer.insideWindow = false
    if app.tooltip.visible:
      app.tooltip.hideTooltip()
    ctl.consumed = true
    app.updateHoverAndCursor(layout, editorLayout)
    return false
  of WindowFocusGainedEvent:
    ctl.pointer.insideWindow = true
    ctl.consumed = true
    app.markGitPanelDirty(delayMs = 0)
    return false
  else:
    discard

  if e.kind == NoEvent:
    app.updateHoverAndCursor(layout, editorLayout)
    return false

  if e.kind in {MouseDownEvent, MouseMoveEvent, MouseUpEvent}:
    ctl.updatePointer(point(e.x, e.y))
  if e.kind == MouseDownEvent and ctl.hasActive:
    app.cancelActiveInteraction()
  if e.kind == MouseDownEvent:
    ctl.pointer.pressed.incl e.button
  elif e.kind == MouseUpEvent:
    ctl.pointer.pressed.excl e.button

  if app.handleOverlayInput(e, layout):
    ctl.consumed = true
    app.updateHoverAndCursor(layout, editorLayout)
    return false

  if ctl.hasActive:
    if e.kind == KeyDownEvent and e.key == KeyEsc:
      app.cancelActiveInteraction()
      ctl.consumed = true
      app.updateHoverAndCursor(layout, editorLayout)
      return false
    elif e.kind == MouseMoveEvent:
      discard ctl.updateInteraction(point(e.x, e.y))
      app.updateActiveInteraction(e, layout, editorLayout)
      ctl.consumed = true
      app.updateHoverAndCursor(layout, editorLayout)
      return false
    elif e.kind == MouseUpEvent:
      app.updateActiveInteraction(e, layout, editorLayout)
      discard ctl.endInteraction(point(e.x, e.y))
      ctl.consumed = true
      app.updateHoverAndCursor(layout, editorLayout)
      return false

  case e.kind
  of MouseDownEvent:
    discard app.handleMouseDown(e, layout, editorLayout)
  of MouseMoveEvent:
    discard app.handleMouseMove(e, layout, editorLayout)
  of MouseUpEvent:
    discard app.handleMouseUp(e, layout, editorLayout)
  of MouseWheelEvent:
    discard app.handleMouseWheel(e, layout, editorLayout)
  of KeyDownEvent:
    discard app.handleKeyDown(e, layout, editorLayout)
  of TextInputEvent:
    discard app.handleTextInput(e, layout, editorLayout)
  else:
    discard
  if e.kind in {MouseDownEvent, MouseMoveEvent, MouseUpEvent, MouseWheelEvent}:
    app.updateHoverAndCursor(layout, editorLayout)
  false
