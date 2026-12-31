## Build the node tree for event routing

import uirelays
import uirelays/screen
import ../ui/node
import ../ui/[file_explorer, git_panel, search_panel, command_palette, context_menu, welcome_screen, theme_selector, location_picker]
import app_layout


template buildWelcomeRoot*(app, layout): Node =
  var root = newNode("welcomeRoot")
  root.bounds = layout.screen
  root.zIndex = 0

  let welcomeNode = newNode("welcomeScreen")
  welcomeNode.bounds = layout.screen
  welcomeNode.zIndex = 1
  welcomeNode.role = nrWelcome
  welcomeNode.hitKind = hkWelcome
  welcomeNode.onMouseDown = proc(n: Node, e: Event): bool =
    return app.welcomeScreen.handleMouse(e, app.width, app.height)
  welcomeNode.onMouseMove = proc(n: Node, e: Event): bool =
    discard app.welcomeScreen.handleMouse(e, app.width, app.height)
    true
  root.addChild(welcomeNode)

  root

template buildEditorRoot*(app, layout): Node =
  var root = newNode("editorRoot")
  root.bounds = layout.screen
  root.zIndex = 0

  let editorLayout = app.editorLayoutFor(layout.editor)
  for paneEntry in editorLayout.panes:
    let paneId = paneEntry.paneId
    let editorNode = newNode("editor-" & $paneId)
    editorNode.bounds = app.paneEditorBounds(editorLayout, paneId)
    editorNode.zIndex = 1
    editorNode.role = nrEditor
    editorNode.paneId = paneId
    editorNode.hitKind = hkEditorText
    root.addChild(editorNode)

    let tabNode = newNode("tabBar-" & $paneId)
    tabNode.bounds = app.paneTabsBounds(editorLayout, paneId)
    tabNode.zIndex = 5
    tabNode.role = nrTabBar
    tabNode.paneId = paneId
    tabNode.hitKind = hkTab
    tabNode.onMouseDown = proc(n: Node, e: Event): bool =
      if app.activatePaneAt(editorLayout, e.x, e.y):
        let activePane = app.activePaneId
        let bar = app.ensurePaneTabBar(activePane)
        if bar.tabsDirty:
          bar.updateLayout(app.uiFont)
        let tabHit = bar.hitTest(point(e.x, e.y))
        result = bar.handleMouse(point(e.x, e.y), true, e.button)
        if result:
          app.focus = afTabs
          if e.button == LeftButton and tabHit.kind == thTab:
            discard app.interaction.beginInteraction(
              ikTabDrag, "tabBar-" & $activePane, e.button,
              point(e.x, e.y), curDefault, paneId = activePane,
              tabId = tabHit.tabId)
        else:
          app.focus = afEditor
    tabNode.onMouseMove = proc(n: Node, e: Event): bool =
      app.ensurePaneTabBar(paneId).handleHover(point(e.x, e.y))
      true
    tabNode.onMouseWheel = proc(n: Node, e: Event): bool =
      return app.ensurePaneTabBar(paneId).handleWheel(e)
    root.addChild(tabNode)

  for splitIdx, splitEntry in editorLayout.splits:
    let splitNode = newNode("editorSplitter")
    let b = splitEntry.bounds
    splitNode.bounds = rect(b.x, b.y, b.w, b.h)
    splitNode.zIndex = 10
    splitNode.role = nrSplitter
    splitNode.hitKind = hkSplitter
    splitNode.paneId = splitIdx
    splitNode.onMouseDown = proc(n: Node, e: Event): bool =
      let sb = splitEntry.bounds
      if e.x >= sb.x and e.x < sb.x + sb.w and e.y >= sb.y and e.y < sb.y + sb.h:
        var cursor = curSizeNS
        if splitEntry.node != nil and splitEntry.node.orientation == soHorizontal:
          cursor = curSizeWE
        return app.interaction.beginInteraction(
          ikResizeSplit, "editorSplitter", e.button, point(e.x, e.y), cursor,
          splitIndex = splitIdx)
      false
    splitNode.onMouseMove = proc(n: Node, e: Event): bool = true
    root.addChild(splitNode)

  if app.searchPanel.isVisible and app.searchPanel.inline:
    let inlineSearchNode = newNode("inlineSearch")
    inlineSearchNode.bounds = app.inlineSearchBoundsFor(editorLayout)
    inlineSearchNode.zIndex = 4
    inlineSearchNode.role = nrPanel
    inlineSearchNode.hitKind = hkControl
    inlineSearchNode.onMouseDown = proc(n: Node, e: Event): bool =
      app.focus = afSearch
      let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
      result = app.searchPanel.handleInlineMouse(ed, e, n.bounds)
      if not app.searchPanel.isVisible:
        app.focus = afEditor
    inlineSearchNode.onMouseMove = proc(n: Node, e: Event): bool =
      let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
      app.searchPanel.handleInlineMouse(ed, e, n.bounds)
    root.addChild(inlineSearchNode)

  # Sidebar resize handle
  if app.sidebarVisible:
    let resizeNode = newNode("sidebarResize")
    resizeNode.bounds = rect(layout.editor.x - 2, TopBarHeight, 4, max(0, layout.screen.h - TopBarHeight - StatusHeight))
    resizeNode.zIndex = 10
    resizeNode.role = nrResizeHandle
    resizeNode.hitKind = hkResizeHandle
    resizeNode.onMouseDown = proc(n: Node, e: Event): bool =
      app.interaction.beginInteraction(
        ikResizeSidebar, "sidebarResize", e.button, point(e.x, e.y),
        curSizeWE, startValue = app.sidebarWidth)
    root.addChild(resizeNode)

  # Sidebar nodes (only one visible at a time)
  if app.sidebarVisible:
    if app.showGitPanel:
      let gitNode = newNode("gitPanel")
      gitNode.bounds = layout.sidebar
      gitNode.role = nrPanel
      gitNode.hitKind = hkPanelBackground
      gitNode.zIndex = 2
      gitNode.onMouseDown = proc(n: Node, e: Event): bool =
        app.focus = afGit
        discard app.gitPanel.handleMouse(e, n.bounds)
        false
      gitNode.onMouseMove = proc(n: Node, e: Event): bool =
        discard app.gitPanel.handleMouse(e, n.bounds)
        true
      gitNode.onMouseWheel = proc(n: Node, e: Event): bool =
        discard app.gitPanel.handleMouse(e, n.bounds)
        true
      root.addChild(gitNode)
    elif app.showSearchPanel:
      let searchNode = newNode("searchPanel")
      searchNode.bounds = layout.sidebar
      searchNode.role = nrPanel
      searchNode.hitKind = hkPanelBackground
      searchNode.zIndex = 2
      searchNode.onMouseDown = proc(n: Node, e: Event): bool =
        app.focus = afSearch
        let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
        return app.searchPanel.handleMouse(ed, e, n.bounds, proc(msg: string) =
          discard app.notificationManager.success(msg))
      searchNode.onMouseMove = proc(n: Node, e: Event): bool =
        let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
        discard app.searchPanel.handleMouse(ed, e, n.bounds, proc(msg: string) = discard)
        false
      searchNode.onMouseWheel = proc(n: Node, e: Event): bool =
        let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
        return app.searchPanel.handleMouse(ed, e, n.bounds, proc(msg: string) = discard)
      root.addChild(searchNode)
    elif app.showDebugPanel:
      let debugNode = newNode("debugSidebar")
      debugNode.bounds = layout.sidebar
      debugNode.role = nrPanel
      debugNode.hitKind = hkPanelBackground
      debugNode.zIndex = 2
      debugNode.onMouseDown = proc(n: Node, e: Event): bool =
        app.focus = afDebug
        return app.debugSidebar.handleMouse(e, n.bounds)
      debugNode.onMouseMove = proc(n: Node, e: Event): bool =
        discard app.debugSidebar.handleMouse(e, n.bounds)
        true
      debugNode.onMouseWheel = proc(n: Node, e: Event): bool =
        return app.debugSidebar.handleMouse(e, n.bounds)
      root.addChild(debugNode)
    elif app.showOutlinePanel:
      let outlineNode = newNode("outlinePanel")
      outlineNode.bounds = layout.sidebar
      outlineNode.role = nrPanel
      outlineNode.hitKind = hkPanelBackground
      outlineNode.zIndex = 2
      outlineNode.onMouseDown = proc(n: Node, e: Event): bool =
        app.focus = afOutline
        return app.outlinePanel.handleMouse(e, n.bounds)
      outlineNode.onMouseMove = proc(n: Node, e: Event): bool =
        discard app.outlinePanel.handleMouse(e, n.bounds)
        true
      outlineNode.onMouseWheel = proc(n: Node, e: Event): bool =
        return app.outlinePanel.handleMouse(e, n.bounds)
      root.addChild(outlineNode)
    else:
      let explorerNode = newNode("fileExplorer")
      explorerNode.bounds = layout.sidebar
      explorerNode.role = nrPanel
      explorerNode.hitKind = hkPanelBackground
      explorerNode.zIndex = 2
      explorerNode.onMouseDown = proc(n: Node, e: Event): bool =
        app.focus = afFiles
        return app.fileExplorer.handleMouse(e, n.bounds)
      explorerNode.onMouseMove = proc(n: Node, e: Event): bool =
        discard app.fileExplorer.handleMouse(e, n.bounds)
        true
      explorerNode.onMouseWheel = proc(n: Node, e: Event): bool =
        return app.fileExplorer.handleMouse(e, n.bounds)
      explorerNode.onMouseUp = proc(n: Node, e: Event): bool =
        return app.fileExplorer.handleMouse(e, n.bounds)
      root.addChild(explorerNode)

  # Right panel resize handle
  if app.aiPanelVisible:
    let rightResizeNode = newNode("rightPanelResize")
    rightResizeNode.bounds = rect(layout.rightPanel.x - 2, TopBarHeight, 4, max(0, layout.screen.h - TopBarHeight - StatusHeight))
    rightResizeNode.zIndex = 10
    rightResizeNode.role = nrResizeHandle
    rightResizeNode.hitKind = hkResizeHandle
    rightResizeNode.onMouseDown = proc(n: Node, e: Event): bool =
      app.interaction.beginInteraction(
        ikResizeRightPanel, "rightPanelResize", e.button, point(e.x, e.y),
        curSizeWE, startValue = app.aiPanelWidth)
    root.addChild(rightResizeNode)

  # Right panel node
  if app.aiPanelVisible:
    let aiNode = newNode("aiPanel")
    aiNode.bounds = layout.rightPanel
    aiNode.role = nrPanel
    aiNode.hitKind = hkPanelBackground
    aiNode.zIndex = 2
    aiNode.onMouseDown = proc(n: Node, e: Event): bool =
      app.focus = afAiPanel
      discard app.aiPanel.handleMouse(e, n.bounds)
      if e.button == LeftButton and app.aiPanel.isSelectingWithMouse():
        # Capture the pointer so drag-selection keeps tracking outside the panel.
        return app.interaction.beginInteraction(
          ikWidgetDrag, "aiPanel", e.button, point(e.x, e.y), curIbeam)
      false
    aiNode.onMouseMove = proc(n: Node, e: Event): bool =
      discard app.aiPanel.handleMouse(e, n.bounds)
      true
    aiNode.onMouseUp = proc(n: Node, e: Event): bool =
      discard app.aiPanel.handleMouse(e, n.bounds)
      true
    aiNode.onMouseWheel = proc(n: Node, e: Event): bool =
      discard app.aiPanel.handleMouse(e, n.bounds)
      true
    root.addChild(aiNode)

  # Terminal node
  if app.showTerminal:
    let termNode = newNode("terminal")
    termNode.bounds = rect(layout.term.x, layout.term.y + TerminalHeaderHeight,
                           layout.term.w, max(0, layout.term.h - TerminalHeaderHeight))
    termNode.zIndex = 3
    termNode.role = nrEditor
    termNode.hitKind = hkEditorText
    root.addChild(termNode)

  # Status bar container (rendered as a whole; clickable sections are child nodes)
  let statusNode = newNode("statusBar")
  statusNode.bounds = layout.status
  statusNode.zIndex = 4
  statusNode.role = nrStatusBar
  statusNode.hitKind = hkOverlayBackground
  root.addChild(statusNode)

  # Clickable sections as child nodes — event delegation via node tree
  let aiBounds = app.aiSectionBounds(layout.status)
  if aiBounds.w > 0:
    let aiNode = newNode("aiSection")
    aiNode.bounds = aiBounds
    aiNode.zIndex = 5
    aiNode.hitKind = hkStatusSection
    aiNode.onMouseDown = proc(n: Node, e: Event): bool =
      app.aiPanelVisible = not app.aiPanelVisible
      if app.aiPanelVisible:
        app.focus = afAiPanel
        app.aiPanel.focused = true
      elif app.focus == afAiPanel:
        app.focus = afEditor
      true
    statusNode.addChild(aiNode)

  let terminalBounds = app.terminalSectionBounds(layout.status)
  if terminalBounds.w > 0:
    let terminalNode = newNode("terminalSection")
    terminalNode.bounds = terminalBounds
    terminalNode.zIndex = 5
    terminalNode.hitKind = hkStatusSection
    terminalNode.onMouseDown = proc(n: Node, e: Event): bool =
      if app.showTerminal and app.bottomPanelTab == "terminal":
        app.showTerminal = false
        if app.focus == afTerminal:
          app.focus = afEditor
      else:
        app.showTerminal = true
        app.bottomPanelTab = "terminal"
        app.focus = afTerminal
      true
    statusNode.addChild(terminalNode)

  let remoteBounds = app.remoteSectionBounds(layout.status)
  if remoteBounds.w > 0:
    let remoteNode = newNode("remoteSection")
    remoteNode.bounds = remoteBounds
    remoteNode.zIndex = 5
    remoteNode.hitKind = hkStatusSection
    remoteNode.onMouseDown = proc(n: Node, e: Event): bool =
      app.openRemoteDialog()
      true
    statusNode.addChild(remoteNode)

  let lspBounds = app.lspSectionBounds(layout.status)
  if lspBounds.w > 0:
    let lspNode = newNode("lspSection")
    lspNode.bounds = lspBounds
    lspNode.zIndex = 5
    lspNode.hitKind = hkStatusSection
    lspNode.onMouseDown = proc(n: Node, e: Event): bool =
      app.showLSPServerMenu(lspNode.bounds)
      true
    statusNode.addChild(lspNode)

  let branchBounds = app.branchSectionBounds(layout.status)
  if branchBounds.w > 0:
    let branchNode = newNode("branchSection")
    branchNode.bounds = branchBounds
    branchNode.zIndex = 5
    branchNode.hitKind = hkStatusSection
    branchNode.onMouseDown = proc(n: Node, e: Event): bool =
      app.showBranchMenu(branchNode.bounds)
      true
    statusNode.addChild(branchNode)

  let diagBounds = app.diagSectionBounds(layout.status)
  if diagBounds.w > 0:
    let diagNode = newNode("diagSection")
    diagNode.bounds = diagBounds
    diagNode.zIndex = 5
    diagNode.hitKind = hkStatusSection
    diagNode.onMouseDown = proc(n: Node, e: Event): bool =
      app.showTerminal = true
      app.bottomPanelTab = "problems"
      true
    statusNode.addChild(diagNode)

  # Line-ending and encoding clickable sections
  let leIdx = app.statusBar.lineEndingIndex
  if leIdx >= 0 and leIdx < app.statusBar.rightSectionBounds.len:
    let leBounds = app.statusBar.rightSectionBounds[leIdx]
    if leBounds.w > 0:
      let leNode = newNode("lineEndingSection")
      leNode.bounds = leBounds
      leNode.zIndex = 5
      leNode.hitKind = hkStatusSection
      leNode.onMouseDown = proc(n: Node, e: Event): bool =
        app.contextMenu.clear()
        let anchor = n.bounds
        template setBufferEol(style: string) =
          if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len and
             not app.buffers[app.currentBuffer].isImage:
            let docId = app.buffers[app.currentBuffer].documentId
            app.buffers[app.currentBuffer].ed.eol = style
            app.buffers[app.currentBuffer].ed.markChanged()
            for i in 0 ..< app.buffers.len:
              if app.buffers[i].documentId == docId and
                 not app.buffers[i].isImage:
                app.buffers[i].ed.eol = style
            app.updateStatus()
        app.contextMenu.addItem("le_lf", "LF", proc() = setBufferEol("\L"))
        app.contextMenu.addItem("le_crlf", "CRLF", proc() = setBufferEol("\C\L"))
        app.contextMenu.addItem("le_cr", "CR", proc() = setBufferEol("\C"))
        app.contextMenu.showAt(anchor.x, anchor.y - app.contextMenu.bounds.h, app.width, app.height)
        true
      statusNode.addChild(leNode)

  let encIdx = app.statusBar.encodingIndex
  if encIdx >= 0 and encIdx < app.statusBar.rightSectionBounds.len:
    let encBounds = app.statusBar.rightSectionBounds[encIdx]
    if encBounds.w > 0:
      let encNode = newNode("encodingSection")
      encNode.bounds = encBounds
      encNode.zIndex = 5
      encNode.hitKind = hkStatusSection
      encNode.onMouseDown = proc(n: Node, e: Event): bool =
        app.contextMenu.clear()
        let anchor = n.bounds
        let currentEncoding = if app.currentBuffer >= 0 and
                                 app.currentBuffer < app.buffers.len:
          app.buffers[app.currentBuffer].ed.encoding
        else:
          "UTF-8"
        app.contextMenu.addItem("enc_current", currentEncoding & " (current)", proc() = discard)
        app.contextMenu.addSeparator()
        for enc in SupportedEncodings:
          app.contextMenu.addItem("enc_reopen_" & enc, "Re-open as " & enc,
                                  app.makeReopenEncodingAction(enc))
        app.contextMenu.addSeparator()
        for enc in SupportedEncodings:
          app.contextMenu.addItem("enc_convert_" & enc, "Convert to " & enc,
                                  app.makeConvertEncodingAction(enc))
        app.contextMenu.showAt(anchor.x, anchor.y - app.contextMenu.bounds.h, app.width, app.height)
        true
      statusNode.addChild(encNode)

  # Title bar buttons node
  let titleNode = newNode("titleBarButtons")
  titleNode.bounds = rect(layout.topBar.x, layout.topBar.y,
                          TitleBarButtonWidth * TitleBarButtonCount, layout.topBar.h)
  titleNode.zIndex = 6
  titleNode.hitKind = hkControl
  titleNode.onMouseDown = proc(n: Node, e: Event): bool =
    if e.y < TopBarHeight and e.x < TitleBarButtonWidth * TitleBarButtonCount:
      let btnIdx = e.x div TitleBarButtonWidth
      case btnIdx:
        of 0:
          if app.sidebarVisible and not app.showGitPanel and not app.showSearchPanel and not app.showDebugPanel and not app.showOutlinePanel:
            app.sidebarVisible = false
          else:
            app.sidebarVisible = true
            app.showGitPanel = false
            app.showSearchPanel = false
            app.showDebugPanel = false
            app.showOutlinePanel = false
        of 1:
          app.showSearchPanel = not app.showSearchPanel
          app.showGitPanel = false
          app.showDebugPanel = false
          app.showOutlinePanel = false
          if app.showSearchPanel:
            app.sidebarVisible = true
            if app.fileExplorer.rootPath.len > 0:
              app.searchPanel.workspaceRoot = app.fileExplorer.rootPath
            let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
            app.searchPanel.show(ed)
            app.focus = afSearch
          else:
            let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
            app.searchPanel.hide(ed)
            if app.focus == afSearch:
              app.focus = afEditor
          if app.tooltip.visible: app.tooltip.hideTooltip()
        of 2:
          if app.sidebarVisible and app.showGitPanel:
            app.sidebarVisible = false
          else:
            app.sidebarVisible = true
            app.showGitPanel = true
            app.showSearchPanel = false
            app.showDebugPanel = false
            app.showOutlinePanel = false
            app.refreshGitPanelNow()
        of 3:
          if app.sidebarVisible and app.showDebugPanel:
            app.sidebarVisible = false
          else:
            app.sidebarVisible = true
            app.showDebugPanel = true
            app.showGitPanel = false
            app.showSearchPanel = false
            app.showOutlinePanel = false
        of 4:
          if app.sidebarVisible and app.showOutlinePanel:
            app.sidebarVisible = false
          else:
            app.sidebarVisible = true
            app.showOutlinePanel = true
            app.showGitPanel = false
            app.showSearchPanel = false
            app.showDebugPanel = false
            app.focus = afOutline
            app.outlinePanel.lastRequestTick = 0
        else: discard
      return true
    false
  titleNode.onMouseMove = proc(n: Node, e: Event): bool =
    true
  root.addChild(titleNode)

  let navNode = newNode("navButtons")
  navNode.bounds = rect(TitleBarButtonWidth * TitleBarButtonCount, 0,
                        8 + 2 * TitleBarButtonWidth, TopBarHeight)
  navNode.zIndex = 6
  navNode.hitKind = hkControl
  navNode.onMouseDown = proc(n: Node, e: Event): bool =
    if e.button != LeftButton:
      return false
    let startX = TitleBarButtonWidth * TitleBarButtonCount + 8
    if e.y >= TopBarHeight or e.x < startX or e.x >= startX + 2 * TitleBarButtonWidth:
      return false
    let navIdx = (e.x - startX) div TitleBarButtonWidth
    if navIdx == 0:
      app.commands.exec("navigate.back")
    else:
      app.commands.exec("navigate.forward")
    true
  navNode.onMouseMove = proc(n: Node, e: Event): bool = true
  root.addChild(navNode)

  let editorActionsNode = newNode("editorActions")
  editorActionsNode.bounds = rect(
    max(0, layout.topBar.w - EditorActionButtonCount * TitleBarButtonWidth),
    0, EditorActionButtonCount * TitleBarButtonWidth, TopBarHeight)
  editorActionsNode.zIndex = 6
  editorActionsNode.hitKind = hkControl
  editorActionsNode.onMouseDown = proc(n: Node, e: Event): bool =
    if e.button != LeftButton:
      return false
    let actionWidth = EditorActionButtonCount * TitleBarButtonWidth
    let startX = layout.topBar.w - actionWidth
    if e.x < startX or e.x >= layout.topBar.w:
      return false
    let actionIdx = (e.x - startX) div TitleBarButtonWidth
    if actionIdx == 0:
      app.commands.exec("editor.splitRight")
    else:
      app.commands.exec("editor.splitDown")
    true
  editorActionsNode.onMouseMove = proc(n: Node, e: Event): bool = true
  root.addChild(editorActionsNode)

  # Terminal header drag/close node
  if app.showTerminal:
    let termHeaderNode = newNode("terminalHeader")
    termHeaderNode.bounds = layout.termHeader
    termHeaderNode.zIndex = 7
    termHeaderNode.role = nrResizeHandle
    termHeaderNode.hitKind = hkResizeHandle
    termHeaderNode.onMouseDown = proc(n: Node, e: Event): bool =
      let hdr = layout.termHeader
      # Close button (rightmost ~30px)
      if e.x > hdr.x + hdr.w - 30:
        app.showTerminal = false
        if app.focus == afTerminal: app.focus = afEditor
        return true
      let strip = app.bottomTabStrip(hdr)
      let pos = point(e.x, e.y)
      if strip.dotsRect.contains(pos):
        app.showTerminalMenu(e.x, e.y)
        return true
      if strip.vtermRect.contains(pos):
        app.showVTermTab()
        return true
      for i, r in strip.extraSessionRects:
        if r.contains(pos):
          if e.x >= r.x + r.w - TermTabCloseWidth:
            app.closeTermSession(i + 1)
          else:
            app.switchTermSession(i + 1)
          return true
      if strip.problemsRect.contains(pos):
        app.bottomPanelTab = "problems"
        return true
      elif strip.termRect.contains(pos):
        app.switchTermSession(0)
        return true
      elif strip.debugRect.contains(pos):
        app.bottomPanelTab = "debug"
        return true
      else:
        # Drag handle area
        return app.interaction.beginInteraction(
          ikResizeTerminal, "terminalHeader", e.button, point(e.x, e.y),
          curSizeNS, startValue = app.terminalHeight)
    root.addChild(termHeaderNode)

    # Diagnostics panel mouse routing node
    if app.bottomPanelTab == "problems":
      let diagPanelNode = newNode("diagPanel")
      diagPanelNode.bounds = rect(layout.term.x, layout.term.y + TerminalHeaderHeight,
                                  layout.term.w, max(0, layout.term.h - TerminalHeaderHeight))
      diagPanelNode.zIndex = 8
      diagPanelNode.role = nrPanel
      diagPanelNode.hitKind = hkPanelBackground
      diagPanelNode.onMouseDown = proc(n: Node, e: Event): bool =
        return app.diagPanel.handleMouse(e, n.bounds)
      diagPanelNode.onMouseMove = proc(n: Node, e: Event): bool =
        discard app.diagPanel.handleMouse(e, n.bounds)
        true
      diagPanelNode.onMouseWheel = proc(n: Node, e: Event): bool =
        return app.diagPanel.handleMouse(e, n.bounds)
      root.addChild(diagPanelNode)

    # Debug panel mouse routing node
    if app.bottomPanelTab == "debug":
      let debugPanelNode = newNode("debugPanel")
      debugPanelNode.bounds = rect(layout.term.x, layout.term.y + TerminalHeaderHeight,
                                   layout.term.w, max(0, layout.term.h - TerminalHeaderHeight))
      debugPanelNode.zIndex = 8
      debugPanelNode.role = nrPanel
      debugPanelNode.hitKind = hkPanelBackground
      debugPanelNode.onMouseDown = proc(n: Node, e: Event): bool =
        return app.debugPanel.handleMouse(e, n.bounds)
      debugPanelNode.onMouseMove = proc(n: Node, e: Event): bool =
        discard app.debugPanel.handleMouse(e, n.bounds)
        true
      debugPanelNode.onMouseWheel = proc(n: Node, e: Event): bool =
        return app.debugPanel.handleMouse(e, n.bounds)
      root.addChild(debugPanelNode)

  root

template buildNodeTree*(app, layout): Node =
  if app.screen == asWelcome:
    buildWelcomeRoot(app, layout)
  else:
    buildEditorRoot(app, layout)
