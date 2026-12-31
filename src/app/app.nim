## Drift Editor - uirelays-based Application

import std/[os, osproc, strutils, json, options, monotimes, times, atomics, tables, sets, sequtils]
import uirelays
import chronos
import ../widgets/[synedit, terminal, vterm]
import ../widgets/theme as synTheme
import ../ui/[tabs, command_palette, search_panel, notification, dialog, context_menu, file_explorer, git_panel, welcome_screen, theme, hover_tooltip, file_dialog, statusbar, icons, theme_loader, theme_selector, location_picker, node, diagnostics_panel, ai_panel, debug_panel, debug_sidebar, outline_panel, remote_dialog, model_select_dialog, completion]
import explorer_context
import ../services/[lsp_thread, lsp_client, ai_thread, ai_model_detector, builtin_ai, remote_server, remote_runner]
import ../services/dap_thread
import ../services/git as gitcmd
import ../core/types
import ../core/config as cfg
import ../core/search_history
import ../core/debug_types
import ../core/recent_files
import ../core/navigation_history
import ../core/keybindings as kb
import ../editor/[marker_manager, color_highlight, git_diff, sticky_scroll, auto_close, indent, pane_tree, word_index]
import ../utils/text
import ../utils/[text_cache, ime_cocoa]
import ../utils/encoding
import ../utils/file_watcher
import ../utils/file_search
import ../utils/file
import ../utils/image_data
import ../utils/resources
import app_layout, hit_test, event_router, app_tree, app_commands, app_palette, commands
import interaction
import macos_capture
import ../ui/diff_view
import ../ui/markdown_preview

type
  Buffer = object
    id: int
    documentId: int
    syncedCacheId: int
    ed: SynEdit
    path: string
    isPinned: bool
    isImage: bool
    image: ImageData
    imageWidth: int
    imageHeight: int
    readOnly: bool
    diffPath: string  ## For diff buffers: the file being diffed
    diffStaged: bool  ## For diff buffers: whether diffing against staged
    diffView: DiffView
    mdPreview: MarkdownPreview
    mdPreviewSourceId: int  ## Source buffer id for Markdown preview buffers
    lastEditTick: int
    lastSaveTick: int
    lastChanged: bool
    wordIdx: BufferIndexer

  ClosedTabInfo* = object
    path*: string
    line*: int
    col*: int

  App* = ref object
    config*: cfg.AppConfig
    initialAiAgent: string  ## Loaded default agent; not persisted when user switches agents at runtime.
    width, height: int
    font: Font
    fm: FontMetrics
    uiFont: Font
    uiFm: FontMetrics
    termFont: Font
    termFm: FontMetrics
    statusFont: Font
    statusFm: FontMetrics
    tooltipFont: Font
    tooltipFm: FontMetrics
    mdHeadingFonts: array[1..6, Font]
    screen*: AppScreen
    sidebarVisible: bool
    showGitPanel: bool
    showSearchPanel: bool
    showDebugPanel: bool
    showOutlinePanel: bool
    showTerminal: bool
    terminalHeight: int
    sidebarWidth: int

    # Diagnostics panel
    diagPanel: DiagnosticsPanel
    debugPanel: DebugPanel
    debugSidebar: DebugSidebar
    outlinePanel: OutlinePanel
    bottomPanelTab: string  ## "terminal", "vterm", "problems" or "debug"

    # Widgets
    tabBar: TabBar
    fileExplorer: FileExplorer
    gitPanel: GitPanel
    statusBar: StatusBar
    terms: seq[Terminal]   ## terminal sessions (F22); one per running shell
    vterm: VTermView       ## full-screen-grid PTY terminal (terminex) tab
    activeTerm: int        ## index into terms
    termNums: seq[int]     ## stable display numbers, parallel to terms
    nextTermNum: int
    commandPalette: CommandPalette
    searchPanel: SearchPanel
    words: WordIndex
    comp: Completion
    themeSelector: ThemeSelector
    notificationManager: NotificationManager
    dialogManager: DialogManager
    contextMenu: ContextMenu
    lspMenu: ContextMenu
    branchMenu: ContextMenu
    inputDialog: InputDialog
    modelSelectDialog: ModelSelectDialog
    remoteDialog: RemoteDialog
    remoteServer: RemoteServer
    welcomeScreen: WelcomeScreen
    fileWatcher: FileWatcher
    tooltip: Tooltip
    locationPicker: LocationPicker

    # Cross-file navigation history (#39)
    navHistory: NavigationHistory
    navRestoring: bool
    navLastPoll: NavLocation
    navHasPoll: bool

    # Debounced Git panel refresh (watcher/save/focus invalidation)
    gitPanelDirty: bool
    gitPanelDirtySinceTick: int
    gitPanelRefreshDueTick: int

    # AI Panel
    aiPanelVisible: bool
    aiPanelWidth: int
    aiPanel: AIPanel

    # AI Thread
    aiThread: AIThread
    acpModelOptions: seq[AcpModelOption]
    acpModelConfigId: string
    acpCurrentModelValue: string
    acpModes: seq[AcpModeOption]
    acpCurrentModeId: string
    acpCommandsJson: string
    acpUsageText: string
    acpModelsReported: bool
    pendingAcpModelPicker: bool

    # Diff View
    diffView: DiffView

    # Componentization
    rootNode*: Node
    commands*: CommandRegistry
    interaction*: InteractionController

    # Buffers
    buffers: seq[Buffer]
    currentBuffer: int
    quitRequested: bool
    editorTree: EditorPaneNode
    activePaneId: int
    nextPaneId: int
    nextBufferId: int
    paneTabBars: Table[int, TabBar]
    recentFiles: seq[RecentFileEntry]

    # Marker management (parallel to buffers)
    bufferMarkers: seq[BufferMarkers]
    lastColorScanCacheIds: seq[int]
    lastDiagLines: seq[seq[int]]
    lastDiffLines: seq[seq[DiffLine]]
    bufferLines: seq[seq[string]]

    # Closed tab history
    closedTabs*: seq[ClosedTabInfo]

    # Clipboard ring
    clipboardHistory*: seq[string]
    clipboardHistoryIndex*: int

    # External change conflict suppression
    externalChangeSuppressed: HashSet[string]
    externalChangePending: HashSet[string]

    # LSP
    lspServer: string
    lspLanguage: string
    lspReadyTick: int
    lspThread: LSPThread
    lspStarting: bool
    lspErrorMsg: string
    hoverMouseX, hoverMouseY: int

    # DAP
    dapThread: DAPThread
    debugState: DebugSessionState
    debugStopThreadId: int
    breakpoints: seq[tuple[path: string; line: int; enabled: bool]]
    hoverPendingPos: int
    hoverPendingLine: int
    hoverPendingCol: int
    hoverPendingTick: int
    hoverRequestPos: int
    hoverRequestPath: string
    hoverRequestId: int
    hoverNextRequestId: int
    # Per-frame input deferred to the post-render action resolution step.
    editorInputActive: bool
    editorInputPaneId: int
    editorInputEvent: Event
    editorInputImmediate: EditAction
    terminalInputActive: bool
    terminalInputEvent: Event
    terminalInputImmediate: TermAction
    terminalInputBounds: coords.Rect
    lastStatusText: string
    lastCurrentLine, lastCurrentCol: int
    lastKeybindingsMtime: float
    lastBracketBuffer: int
    lastBracketCursorOff: int
    lastBracketCacheId: int
    lastBracketCursorPos: int
    aiChipsSelCacheValid: bool
    aiChipsSelCacheId, aiChipsSelA, aiChipsSelB: int
    aiChipsSelText: string

const
  TerminalHeight = 200
  GitPanelRefreshDebounceMs = 400
  GitPanelRefreshMaxDelayMs = 1500
  # Bottom-panel header geometry (shared by render and hit testing)
  BottomTabWidth = 90          ## Problems / Terminal / Debug tab cells
  VTermTabWidth = 76           ## PTY tab cell anchored left of the close button
  TermDotsWidth = 24           ## ⋯ menu zone at the right edge of Terminal tab
  TermTabCloseWidth = 16       ## × zone at the right of an extra session tab

proc focus*(app: App): AppFocus {.inline.} =
  app.interaction.focus.area
proc `focus=`*(app: App; area: AppFocus) {.inline.} =
  app.interaction.focus.area = area
proc mouseX*(app: App): int {.inline.} =
  app.interaction.pointer.pos.x
proc `mouseX=`*(app: App; x: int) {.inline.} =
  app.interaction.pointer.pos.x = x
proc mouseY*(app: App): int {.inline.} =
  app.interaction.pointer.pos.y
proc `mouseY=`*(app: App; y: int) {.inline.} =
  app.interaction.pointer.pos.y = y

template term*(app: App): untyped =
  ## The active terminal session. Kept spelled `app.term` so the many call
  ## sites read as before; sessions are managed in app_terminal.
  app.terms[app.activeTerm]

proc markGitPanelDirty*(app: App; delayMs = GitPanelRefreshDebounceMs;
                        nowTick = getTicks()) =
  ## Schedule a debounced Git panel refresh. Repeated events are coalesced, and
  ## a continuous stream still triggers a refresh within the max delay window.
  if app.gitPanel == nil or app.gitPanel.currentPath.len == 0:
    return
  if not app.gitPanelDirty:
    app.gitPanelDirty = true
    app.gitPanelDirtySinceTick = nowTick
  let maxDue = app.gitPanelDirtySinceTick + GitPanelRefreshMaxDelayMs
  app.gitPanelRefreshDueTick = min(nowTick + delayMs, maxDue)

proc refreshGitPanelNow*(app: App) =
  ## Refresh the repository immediately and clear any pending debounced refresh.
  app.gitPanelDirty = false
  app.gitPanelDirtySinceTick = 0
  app.gitPanelRefreshDueTick = 0
  if app.gitPanel != nil and app.gitPanel.currentPath.len > 0:
    app.gitPanel.updateRepository()

proc maybeRefreshGitPanel*(app: App; nowTick = getTicks()): bool =
  ## Run a pending debounced refresh once due, but only while the panel is
  ## visible. Hidden-panel dirtiness is kept until the panel is shown again.
  if not app.gitPanelDirty or nowTick < app.gitPanelRefreshDueTick:
    return false
  if app.gitPanel == nil or app.gitPanel.currentPath.len == 0:
    app.gitPanelDirty = false
    app.gitPanelDirtySinceTick = 0
    app.gitPanelRefreshDueTick = 0
    return false
  if not app.showGitPanel or not app.sidebarVisible:
    return false
  app.refreshGitPanelNow()
  true

proc editorTheme(app: App): synTheme.Theme =
  ## Build a SynEdit theme from the current UI theme, respecting bracketHighlight config.
  result = driftSyneditTheme()
  if not app.config.bracketHighlight:
    result.bracketBg = color(0, 0, 0, 0)

proc renderTitleBarButtons(app: App) =
  let bg = currentTheme.getColor(tcBackground)
  let surface = currentTheme.getColor(tcSurface)
  let accent = currentTheme.getColor(tcAccent)
  let buttonAreaW = TitleBarButtonWidth * TitleBarButtonCount
  fillRect(rect(0, 0, buttonAreaW, TopBarHeight), bg)
  for i in 0..<TitleBarButtonCount:
    let bx = i * TitleBarButtonWidth
    let bounds = rect(bx, 0, TitleBarButtonWidth, TopBarHeight)
    let active = case i
      of 0: app.sidebarVisible and not app.showGitPanel and not app.showSearchPanel and not app.showDebugPanel and not app.showOutlinePanel
      of 1: app.sidebarVisible and app.showSearchPanel
      of 2: app.sidebarVisible and app.showGitPanel
      of 3: app.sidebarVisible and app.showDebugPanel
      of 4: app.sidebarVisible and app.showOutlinePanel
      else: false
    let hovered = app.mouseY < TopBarHeight and app.mouseX >= bx and app.mouseX < bx + TitleBarButtonWidth
    if active:
      fillRect(bounds, surface)
      fillRect(rect(bx, 0, TitleBarButtonWidth, 2), accent)
    elif hovered:
      fillRect(bounds, color(255, 255, 255, 20))
    let iconId = case i
      of 0: iiExplorer
      of 1: iiSearch
      of 2: iiGitBranch
      of 3: iiBug
      of 4: iiListTree
      else: iiNone
    drawIcon(iconId, bx + (TitleBarButtonWidth - 16) div 2, (TopBarHeight - 16) div 2)

  # Navigation back/forward (#39): divider + two buttons after the switchers.
  let navStartX = TitleBarButtonWidth * TitleBarButtonCount
  fillRect(rect(navStartX + 4, 6, 1, TopBarHeight - 12), currentTheme.getColor(tcBorder))
  let navIcons = [iiArrowLeft, iiArrowRight]
  for i, iconId in navIcons:
    let bx = navStartX + 8 + i * TitleBarButtonWidth
    let bounds = rect(bx, 0, TitleBarButtonWidth, TopBarHeight)
    let enabled = app.navHistory != nil and
      (if i == 0: app.navHistory.canBack else: app.navHistory.canForward)
    if enabled and bounds.contains(point(app.mouseX, app.mouseY)):
      fillRect(bounds, color(255, 255, 255, 20))
    let alpha = if enabled: 1.0 else: 0.35
    drawIcon(iconId, bx + (TitleBarButtonWidth - 16) div 2, (TopBarHeight - 16) div 2, alpha)

  let actionIcons = [iiSplitHorizontal, iiSplitVertical]
  for i, iconId in actionIcons:
    let bx = app.width - (EditorActionButtonCount - i) * TitleBarButtonWidth
    let bounds = rect(bx, 0, TitleBarButtonWidth, TopBarHeight)
    if bounds.contains(point(app.mouseX, app.mouseY)):
      fillRect(bounds, color(255, 255, 255, 20))
    drawIcon(iconId, bx + (TitleBarButtonWidth - 16) div 2, (TopBarHeight - 16) div 2)

proc setTheme*(app: App, name: string) =
  if name.len == 0:
    return
  setTheme(loadThemeByName(name))
  for i in 0 ..< app.buffers.len:
    app.buffers[i].ed.theme = app.editorTheme()
    if app.buffers[i].diffView != nil:
      app.buffers[i].diffView.leftEd.theme = driftSyneditTheme()
      app.buffers[i].diffView.rightEd.theme = driftSyneditTheme()
      app.buffers[i].diffView.applyDecorations()
  for i in 0 ..< app.terms.len:
    app.terms[i].ed.theme = driftSyneditTheme()
  app.comp.theme = app.editorTheme()

proc saveAppConfig(app: App) =
  ## Persist config but keep the originally-loaded default agent,
  ## so runtime agent switches do not alter the saved default.
  var saved = app.config
  saved.aiAgent = app.initialAiAgent
  app.searchPanel.saveSearchState(saved)
  cfg.saveConfig(saved)
  saveSearchHistory(app.searchPanel.searchHistory)

proc applyTheme*(app: App, name: string) =
  if name.len == 0 or app.config.theme == name:
    return
  app.setTheme(name)
  app.config.theme = name
  saveAppConfig(app)


include app_ai


proc showInlineSearch*(app: App) =
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return
  let buffer = addr app.buffers[app.currentBuffer]
  if buffer.isImage or buffer.diffPath.len > 0 or buffer.mdPreview != nil:
    return
  app.searchPanel.showInline(addr buffer.ed)
  app.showSearchPanel = false
  app.focus = afSearch

proc showWorkspaceSearch*(app: App) =
  app.showSearchPanel = true
  app.showGitPanel = false
  app.showDebugPanel = false
  app.showOutlinePanel = false
  app.sidebarVisible = true
  app.searchPanel.mode = smWorkspace
  if app.fileExplorer.rootPath.len > 0:
    app.searchPanel.workspaceRoot = app.fileExplorer.rootPath
  let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
    addr app.buffers[app.currentBuffer].ed
  else:
    nil
  app.searchPanel.show(ed)
  app.focus = afSearch

proc createApp*(config: cfg.AppConfig = cfg.defaultConfig()): App =
  var app = App(config: config, initialAiAgent: config.aiAgent, interaction: newInteractionController(), screen: asWelcome, currentBuffer: -1, editorTree: newEditorPaneTree(), activePaneId: 0, nextPaneId: 1, nextBufferId: 0, sidebarVisible: true, showGitPanel: false, showSearchPanel: false, showDebugPanel: false, showOutlinePanel: false, terminalHeight: TerminalHeight, sidebarWidth: SidebarWidth, aiPanelVisible: false, aiPanelWidth: RightPanelWidth, hoverPendingPos: -1, hoverPendingTick: high(int), hoverRequestPos: -1, hoverRequestId: -1, aiPanel: newAIPanel(aiPlaceholder(config.aiAgent)), debugState: dssOff, debugStopThreadId: 0, breakpoints: @[], closedTabs: @[], clipboardHistory: @[], clipboardHistoryIndex: 0, externalChangeSuppressed: initHashSet[string](), externalChangePending: initHashSet[string]())
  app.lastBracketCacheId = -1
  app.refreshAiIdentity()
  app.aiPanel.modelPreset = config.aiModelPreset
  proc sendAiPrompt(promptText: string) =
    if app.aiThread == nil:
      app.aiThread = newAIThread(app.config, aiWorkspaceRoot(app))
    app.aiThread.sendMessage(promptText)
    app.aiPanel.isStreaming = true

  app.aiPanel.onSend = proc(text: string) =
    # Build the prompt from the active context chips (path + cursor line +
    # selection), honoring chips the user removed above the composer.
    app.refreshAiContextChips()
    sendAiPrompt(app.buildAiPrompt(text))
    if app.remoteServer != nil and app.remoteServer.isRunning():
      app.remoteServer.pushRemoteOutbound($(%*{"type": "ai.user", "text": text}))
  let startNewChat = proc() =
    if app.aiThread != nil:
      app.aiThread.newSession()
    app.aiPanel.clearChat()
    if app.remoteServer != nil and app.remoteServer.isRunning():
      app.remoteServer.pushRemoteOutbound($(%*{"type": "ai.cleared"}))
  app.aiPanel.onNewSession = startNewChat
  app.aiPanel.onNewChat = startNewChat
  app.aiPanel.onStop = proc() =
    if app.aiThread != nil:
      app.aiThread.cancel()
  app.aiPanel.acpModelMode = not isHttpAgent(config.aiAgent)
  app.aiPanel.showModelControls = true
  app.aiPanel.onAgentMenu = proc(x, y: int) =
    app.contextMenu.clear()
    app.contextMenu.addItem("newchat", "New Chat", proc() =
      if app.aiPanel.onNewChat != nil:
        app.aiPanel.onNewChat())
    app.contextMenu.addSeparator()
    for p in CommonAgents:
      app.contextMenu.addCheckbox(p.id, p.label, p.id == app.config.aiAgent,
                                  app.makeSelectAgentAction(p.id))
    if app.acpModes.len > 0 and not isHttpAgent(app.config.aiAgent):
      app.contextMenu.addSeparator()
      for m in app.acpModes:
        app.contextMenu.addCheckbox("mode-" & m.id, "Mode: " & m.label,
          m.id == app.acpCurrentModeId, app.makeSelectModeAction(m.id))
    if isHttpAgent(app.config.aiAgent):
      app.contextMenu.addSeparator()
      app.contextMenu.addItem("apikey", "Set API Key", proc() = app.promptApiKey())
      app.contextMenu.addItem("baseurl", "Set Base URL", proc() = app.promptBaseUrl())
    app.contextMenu.showAt(x, y, app.width, app.height)
    discard app.interaction.consume()
  app.aiPanel.onModelMenu = proc(x, y: int) =
    if isHttpAgent(app.config.aiAgent):
      app.showUnifiedModelDialog()
    else:
      app.showAcpModelDialog()
  app.aiPanel.onPlanModeToggle = proc() =
    app.aiPanel.planMode = not app.aiPanel.planMode
    if app.aiThread != nil:
      app.aiThread.togglePlanMode()
  app.aiPanel.onVariantsMenu = proc(x, y: int) =
    # Reasoning-effort variants are provider-specific; build from the active model.
    let (providerId, _) = cfg.effectiveModel(app.config)
    app.contextMenu.clear()
    for eff in reasoningVariants(providerId):
      app.contextMenu.addItem(eff, capitalizeAscii(eff), app.makeSelectEffortAction(eff))
    app.contextMenu.showAt(x, y, app.width, app.height)
    discard app.interaction.consume()
  app.aiPanel.onMoreMenu = proc(x, y: int) =
    # Overflow menu for secondary toolbar controls on narrow panels (#60).
    app.contextMenu.clear()
    app.contextMenu.addItem("togglePlanMode",
      if app.aiPanel.planMode: "Switch to Build Mode" else: "Switch to Plan Mode",
      proc() =
        app.aiPanel.planMode = not app.aiPanel.planMode
        if app.aiThread != nil:
          app.aiThread.togglePlanMode())
    if app.aiPanel.showVariants:
      app.contextMenu.addSeparator()
      let (providerId, _) = cfg.effectiveModel(app.config)
      for eff in reasoningVariants(providerId):
        app.contextMenu.addCheckbox(eff, "Reasoning: " & capitalizeAscii(eff),
          checked = eff == app.aiPanel.reasoningEffort,
          action = app.makeSelectEffortAction(eff))
    app.contextMenu.showAt(x, y, app.width, app.height)
    discard app.interaction.consume()
  app.refreshThinkingControls()
  return app

proc clearHoverState(app: App; clearPending: bool = true) =
  app.hoverRequestId = -1
  app.hoverRequestPos = -1
  app.hoverRequestPath = ""
  if clearPending:
    app.hoverPendingPos = -1
    app.hoverPendingTick = high(int)

proc clearPendingHover(app: App) =
  app.hoverPendingPos = -1
  app.hoverPendingTick = high(int)


include app_lang
include app_status
include app_buffers
include app_navigation
include app_terminal
include app_panes
include app_md_preview
include app_lsp
include app_git


include app_debug
include app_editor
include app_hit_test
include app_cursors
include app_interaction

proc toggleRemoteServer(app: App)
proc openRemoteDialog(app: App)

# Forward declarations for public API procs defined after init.
proc openFile*(app: App, path: string): bool
proc openFolder*(app: App, path: string)
proc newFile*(app: App)

proc workspaceRoot(app: App): string =
  if app.fileExplorer.rootPath.len > 0:
    return app.fileExplorer.rootPath
  getCurrentDir()

proc resolveOpenPath*(app: App; arg: string): tuple[path: string, truncated: bool] =
  ## Resolve a user-typed path/name for open-by-name. Absolute or existing
  ## relative paths win; otherwise use the bounded project file resolver.
  if arg.len == 0:
    return ("", false)
  let root = app.workspaceRoot()
  var base = root
  if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len and
     app.buffers[app.currentBuffer].path.len > 0:
    base = app.buffers[app.currentBuffer].path.parentDir
  var prefer: seq[string] = @[]
  if root.len > 0: prefer.add root
  for b in app.buffers:
    if b.path.len > 0:
      let d = b.path.parentDir
      if d.len > 0 and d notin prefer: prefer.add d
  result.path = findFileSmart(prefer, base, arg, result.truncated)

proc wireSearchCallbacks(app: App) =
  app.searchPanel.onWorkspaceResultClick = proc(path: string; line, col: int) =
    if fileExists(path):
      discard app.openBuffer(path)
      if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
        app.gotoLineBytesNav(app.currentBuffer, line + 1, col)
  app.searchPanel.onCollectUnsaved = proc(): seq[tuple[path: string, text: string]] =
    result = @[]
    for b in app.buffers:
      if b.path.len > 0 and not b.isImage and b.diffPath.len == 0 and b.ed.changed:
        result.add((b.path, b.ed.fullText()))

proc init*(app: App) =
  let layout = createWindow(app.config.windowWidth, app.config.windowHeight)
  app.width = layout.width
  app.height = layout.height
  setWindowTitle(app.config.windowTitle)

  let resDir = resourceDir()
  let codeFontPath = resDir / "FiraCode-Regular.ttf"
  let uiFontPath = resDir / "Roboto-Regular.ttf"
  let termFontPath = resDir / "CascadiaMono.ttf"

  app.font = openFont(codeFontPath, 14, app.fm)
  if app.font.int == 0:
    stderr.writeLine("Fatal: failed to load code font: " & codeFontPath)
    quit(1)

  app.uiFont = openFont(uiFontPath, 13, app.uiFm)
  if app.uiFont.int == 0:
    app.uiFont = app.font
    app.uiFm = app.fm
  app.aiPanel.codeFont = app.font

  app.termFont = openFont(termFontPath, 14, app.termFm)
  if app.termFont.int == 0:
    app.termFont = app.font
    app.termFm = app.fm

  app.statusFont = openFont(uiFontPath, 12, app.statusFm)
  if app.statusFont.int == 0:
    app.statusFont = app.uiFont
    app.statusFm = app.uiFm

  app.tooltipFont = openFont(codeFontPath, 12, app.tooltipFm)
  if app.tooltipFont.int == 0:
    app.tooltipFont = app.font
    app.tooltipFm = app.fm

  let mdHeadingSizes = [24, 20, 17, 15, 13, 13]
  for lv in 1 .. 6:
    var hfm = FontMetrics()
    let hf = openFont(uiFontPath, mdHeadingSizes[lv - 1], hfm, {FontStyle.bold})
    app.mdHeadingFonts[lv] = if hf.int != 0: hf else: app.uiFont

  # Load theme from config
  setTheme(loadThemeByName(app.config.theme))
  app.words = WordIndex()
  app.navHistory = newNavigationHistory()
  app.comp = initCompletion(app.font)
  app.comp.theme = app.editorTheme()

  setIconScale(layout.scaleX)
  loadIcons()
  installTextCache()
  installImeShim()

  # Editor pane tab bars
  app.tabBar = app.ensurePaneTabBar(0)

  # File explorer
  app.fileExplorer = newFileExplorer()
  app.fileExplorer.onFileOpen = proc(path: string) =
    discard app.openBuffer(path)

  # File watcher for auto-refresh
  app.fileWatcher = newFileWatcher()

  # Git panel
  app.gitPanel = newGitPanel()
  app.gitPanel.onReview = proc() = app.reviewChanges()
  app.gitPanel.onShowDiff = proc(path: string, staged: bool) = app.showDiffView(path, staged)

  # Diagnostics panel
  app.diagPanel = newDiagnosticsPanel()
  app.diagPanel.onNavigate = proc(uri: string; line, col: int) =
    let path = decodeFileUri(uri)
    let idx = app.openBuffer(path)
    if idx < 0:
      discard app.notificationManager.error("Cannot open file: " & path.extractFilename)
    else:
      if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
        app.gotoLineNav(app.currentBuffer, line + 1, col)  ## line is 0-based from LSP, col is 0-based

  # Debug panel
  app.debugPanel = newDebugPanel()
  app.debugPanel.onNavigate = proc(path: string; line, col: int) =
    if path.len == 0: return
    let idx = app.openBuffer(path)
    if idx >= 0 and app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
      app.gotoLineNav(app.currentBuffer, line, col)
  app.debugPanel.onVariablesRequest = proc(variablesReference: int) =
    if app.dapThread != nil and app.dapThread.isReady.load(moAcquire):
      app.dapThread.requestVariables(variablesReference)
  app.debugPanel.onEvaluate = proc(expression: string) =
    if app.dapThread != nil and app.dapThread.isReady.load(moAcquire):
      app.dapThread.requestEvaluate(expression)
    else:
      app.debugPanel.addOutput("Debug session not ready")
  app.debugPanel.onEditVariableRequest = proc(node: DebugTreeNode) =
    app.inputDialog.title = "Set Variable"
    app.inputDialog.prompt = "New value for " & node.name & ":"
    app.inputDialog.text = node.value
    app.inputDialog.centerOnScreen(app.width, app.height)
    app.inputDialog.onResult = proc(confirmed: bool, text: string) =
      if confirmed:
        app.debugPanel.confirmSetVariable(text)
    app.inputDialog.show()
  app.debugPanel.onSetVariable = proc(variablesReference: int; name: string; value: string) =
    if app.dapThread != nil and app.dapThread.isReady.load(moAcquire):
      app.dapThread.requestSetVariable(variablesReference, name, value)
    else:
      app.debugPanel.addOutput("Debug session not ready")
  app.debugPanel.onInputFocus = proc() =
    app.focus = afDebugPanel

  # Debug sidebar
  app.debugSidebar = newDebugSidebar()
  app.debugSidebar.onStartDebug = proc() =
    app.startOrContinueDebugging()
  app.debugSidebar.onStopDebug = proc() =
    app.stopDebugging()
  app.debugSidebar.onContinue = proc() =
    app.continueDebugging()
  app.debugSidebar.onStepOver = proc() =
    app.stepOverDebugging()
  app.debugSidebar.onStepInto = proc() =
    app.stepIntoDebugging()
  app.debugSidebar.onStepOut = proc() =
    app.stepOutDebugging()
  app.debugSidebar.onNavigate = proc(path: string; line, col: int) =
    if path.len == 0: return
    let idx = app.openBuffer(path)
    if idx >= 0 and app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
      app.gotoLineNav(app.currentBuffer, line, col)

  # Outline sidebar
  app.outlinePanel = newOutlinePanel()
  app.outlinePanel.onJump = proc(line, col: int) =
    if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
      app.gotoLineNav(app.currentBuffer, line + 1, col)
  app.outlinePanel.onRefresh = proc() =
    app.requestOutlineSymbolsNow()

  # LSP
  app.lspLanguage = "nim"
  app.lspServer = app.lspServerForLanguage("nim")
  if app.lspServer.len == 0:
    app.lspServer = "minlsp"

  app.statusBar = newStatusBar()

  # Terminal (first session; more via New Terminal, F22)
  app.terms = @[createTerminal(app.termFont, driftSyneditTheme())]
  app.activeTerm = 0
  app.termNums = @[1]
  app.nextTermNum = 2
  app.vterm = createVTermView(app.termFont)

  # Overlays
  app.commandPalette = newCommandPalette()
  app.themeSelector = newThemeSelector()
  app.commands = newCommandRegistry()
  app.searchPanel = newSearchPanel(app.uiFont, app.uiFm, app.config)
  app.wireSearchCallbacks()
  app.notificationManager = newNotificationManager(rect(0, 0, app.width, app.height), app.uiFont)
  app.dialogManager = newDialogManager()
  app.contextMenu = newContextMenu(app.uiFont)
  app.lspMenu = newContextMenu(app.uiFont)
  app.branchMenu = newContextMenu(app.uiFont)
  app.inputDialog = newInputDialog("", "", app.uiFont)
  app.modelSelectDialog = newModelSelectDialog(app.uiFont)
  app.remoteServer = newRemoteServer()
  app.remoteDialog = newRemoteDialog(app.uiFont)
  app.remoteDialog.onToggleServer = proc() = app.toggleRemoteServer()

  # Welcome screen
  app.welcomeScreen = newWelcomeScreen()
  app.welcomeScreen.onNewFile = proc() =
    app.newBuffer()
    app.hideWelcome()
  app.welcomeScreen.onOpenFile = proc() =
    if app.openFileDialog():
      app.hideWelcome()
  app.welcomeScreen.onOpenFolder = proc() =
    if app.openFolderDialog():
      app.hideWelcome()
  app.welcomeScreen.onOpenRecent = proc(path: string) =
    var isFolder = false
    for f in app.recentFiles:
      if f.path == path:
        isFolder = f.isFolder
        break
    if isFolder:
      if dirExists(path):
        app.openFolder(path)
        app.addRecentFolder(path)
        app.hideWelcome()
    else:
      if startAccessingRecentFile(app.recentFiles, path):
        discard app.openBuffer(path)
        app.addRecentFile(path)
        app.hideWelcome()
      else:
        app.recentFiles = loadRecentFiles()
        app.welcomeScreen.updateRecentFilesWithPins(recentItems(app.recentFiles), app.config.pinnedRecentFiles)
  app.welcomeScreen.onShowTooltip = proc(text: string; x, y: int) =
    app.tooltip.showTooltip(text, x, y)
  app.welcomeScreen.onHideTooltip = proc() =
    app.tooltip.hideTooltip()
  app.welcomeScreen.onShowDocumentation = proc() =
    let readme = getAppDir() / "README.md"
    if fileExists(readme):
      discard app.openBuffer(readme)
      app.hideWelcome()
  app.welcomeScreen.onPinToggle = proc(path: string; pinned: bool) =
    if pinned:
      if path notin app.config.pinnedRecentFiles:
        app.config.pinnedRecentFiles.insert(path, 0)
    else:
      app.config.pinnedRecentFiles.keepItIf(it != path)
    saveAppConfig(app)

  # Load persisted recent files
  app.recentFiles = loadRecentFiles()
  app.welcomeScreen.updateRecentFilesWithPins(recentItems(app.recentFiles), app.config.pinnedRecentFiles)

  # Load persisted search history separately from config.
  let persistedSearchHistory = loadSearchHistory()
  if persistedSearchHistory.len > 0:
    app.searchPanel.searchHistory = mergeSearchHistory(app.searchPanel.searchHistory, persistedSearchHistory)
    if app.searchPanel.searchHistory.len > 0 and app.searchPanel.findText.len == 0 and app.config.searchRememberOptions:
      app.searchPanel.findText = app.searchPanel.searchHistory[^1]
      app.searchPanel.findCursor = app.searchPanel.findText.len

  # Tooltip
  app.tooltip = newTooltip()

  # Location picker (goto-definition with multiple results)
  app.locationPicker = newLocationPicker()
  app.locationPicker.onSelect = proc(loc: Location) =
    let path = decodeFileUri(loc.uri)
    if fileExists(path):
      discard app.openBuffer(path)
      if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
        let line = loc.range.start.line
        let col = loc.range.start.character
        app.gotoLineNav(app.currentBuffer, line + 1, col)

  # Command palette (registered in app_palette.nim)
  registerPaletteCommands(app)


proc openFile*(app: App, path: string): bool =
  if not fileExists(path):
    return false
  discard app.openBuffer(path)
  app.addRecentFile(path)
  return true

proc configureStartupView*(app: App; showAi: bool;
                           sidebarPanel, bottomPanel: string) =
  ## Apply command-line startup panel choices after init and after opening the
  ## workspace/file. Empty strings leave the normal defaults alone.
  if showAi:
    app.aiPanelVisible = true
  if sidebarPanel.len > 0:
    case sidebarPanel
    of "none":
      app.sidebarVisible = false
    of "explorer":
      app.sidebarVisible = true
      app.showSearchPanel = false
      app.showGitPanel = false
      app.showDebugPanel = false
      app.showOutlinePanel = false
    of "search":
      app.sidebarVisible = true
      app.showSearchPanel = true
      app.showGitPanel = false
      app.showDebugPanel = false
      app.showOutlinePanel = false
      if app.fileExplorer.rootPath.len > 0:
        app.searchPanel.workspaceRoot = app.fileExplorer.rootPath
      let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
        addr app.buffers[app.currentBuffer].ed
      else:
        nil
      app.searchPanel.show(ed)
      app.focus = afSearch
    of "git":
      app.sidebarVisible = true
      app.showSearchPanel = false
      app.showGitPanel = true
      app.showDebugPanel = false
      app.showOutlinePanel = false
    of "debug":
      app.sidebarVisible = true
      app.showSearchPanel = false
      app.showGitPanel = false
      app.showDebugPanel = true
      app.showOutlinePanel = false
    of "outline":
      app.sidebarVisible = true
      app.showSearchPanel = false
      app.showGitPanel = false
      app.showDebugPanel = false
      app.showOutlinePanel = true
      app.outlinePanel.lastRequestTick = 0
    else:
      discard
  if bottomPanel.len > 0:
    if bottomPanel == "none":
      app.showTerminal = false
    else:
      app.showTerminal = true
      app.bottomPanelTab = bottomPanel
      if bottomPanel == "vterm":
        app.focus = afTerminal

proc setStartupPosition*(app: App; line, col: int) =
  ## Move the current editor to a 1-based line/column after opening a file.
  if line < 1 or app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return
  app.gotoLineNav(app.currentBuffer, line, max(col - 1, 0))
  app.updateStatus()

proc openFolder*(app: App, path: string) =
  if dirExists(path):
    app.fileExplorer.setRootPath(path)
    app.gitPanel.currentPath = path
    app.refreshGitPanelNow()
    app.searchPanel.workspaceRoot = path
    app.fileWatcher.addDir(path)

proc buildQuickOpenFiles(app: App): seq[FileItem] =
  var seen: seq[string] = @[]
  var items: seq[FileItem] = @[]
  proc addItem(path: string) =
    if path.len == 0: return
    let path = normalizedPath(path)
    for s in seen:
      if s == path: return
    seen.add(path)
    items.add(FileItem(name: path.extractFilename, path: path))

  # 1. Open buffers
  for b in app.buffers:
    addItem(b.path)

  # 2. Recent files (skip folders - quick open is for files only)
  for f in app.recentFiles:
    if not f.isFolder:
      addItem(f.path)

  # 3. Workspace files: fast git listing, or bounded project walk if not a repo.
  let root = app.workspaceRoot()
  var listed = false
  let gitLs = execCmdEx("git ls-files", workingDir = root)
  if gitLs.exitCode == 0:
    for line in splitLines(gitLs.output):
      if line.len > 0 and not line.isIgnoredRelPath:
        addItem(root / line)
        listed = true
  if not listed:
    var truncated = false
    for path in walkProjectFiles(root, truncated):
      addItem(path)

  return items

proc newFile*(app: App) =
  app.newBuffer()

proc heartbeat() {.async.} =
  while true:
    await sleepAsync(chronos.timer.milliseconds(16))

proc showLocationPicker*(app: App, locations: seq[Location]) =
  if locations.len == 0:
    return
  if locations.len == 1:
    if app.locationPicker.onSelect != nil:
      app.locationPicker.onSelect(locations[0])
    return

  var items: seq[LocationItem] = @[]
  for loc in locations:
    let path = decodeFileUri(loc.uri)
    let display = path.extractFilename & " :" & $(loc.range.start.line + 1) & ":" & $(loc.range.start.character + 1)
    items.add(LocationItem(display: display, loc: loc))

  app.locationPicker.show(items, app.mouseX, app.mouseY)

proc showSymbolPicker*(app: App, path: string, symbols: seq[LSPSymbol]) =
  ## Show a picker for LSP document/workspace symbols.
  if symbols.len == 0:
    discard app.notificationManager.info("No symbols found")
    return
  if symbols.len == 1:
    let s = symbols[0]
    let loc = Location(uri: s.uri, range: s.range)
    if app.locationPicker.onSelect != nil:
      app.locationPicker.onSelect(loc)
    return

  var items: seq[LocationItem] = @[]
  for s in symbols:
    let loc = Location(uri: s.uri, range: s.range)
    items.add(LocationItem(display: s.name, loc: loc))
  app.locationPicker.show(items, app.mouseX, app.mouseY)


proc reloadKeybindingsIfChanged(app: App) =
  ## Hot-reload keybindings.toml when its mtime changes.
  let path = kb.keybindingsPath()
  if not fileExists(path):
    return
  let mtime = getFileInfo(path).lastWriteTime.toUnixFloat()
  if app.lastKeybindingsMtime <= 0:
    app.lastKeybindingsMtime = mtime
    return
  if abs(mtime - app.lastKeybindingsMtime) < 0.5:
    return
  app.lastKeybindingsMtime = mtime
  let overrides = kb.loadKeybindings(path)
  var applied = 0
  for cmdId, binding in overrides.pairs:
    if app.commands.hasCommand(cmdId):
      app.commands.bindKey(binding.mods, binding.key, cmdId)
      inc applied
    else:
      stderr.writeLine("[keybindings] unknown command id: " & cmdId)
  if applied > 0:
    stderr.writeLine("[keybindings] hot-reloaded " & $applied & " override(s)")

proc stepWordIndex(app: App) =
  for i in 0 ..< app.buffers.len:
    let b = app.buffers[i]
    if not b.isImage and b.diffPath.len == 0 and b.mdPreview == nil and
       b.wordIdx.needsIndexing(b.ed):
      discard app.words.indexSlice(b.ed, app.buffers[i].wordIdx)
      break

include app_remote

proc run*(app: App; screenshotPath = ""; screenshotDelayMs = 1000) =
  # Command system init (done here so template can see all app procs)
  initCommands(app)

  # Apply user keybinding overrides from ~/.config/drift/keybindings.toml
  kb.ensureDefaultKeybindingsFile(kb.keybindingsPath())
  let kbOverrides = kb.loadKeybindings(kb.keybindingsPath())
  for cmdId, binding in kbOverrides.pairs:
    if app.commands.hasCommand(cmdId):
      app.commands.bindKey(binding.mods, binding.key, cmdId)
    else:
      stderr.writeLine("[keybindings] unknown command id: " & cmdId)

  var running = true
  app.welcomeScreen.show()
  asyncSpawn heartbeat()

  var lastFrameTime = getMonoTime()
  let runStart = lastFrameTime
  var screenshotTaken = false
  while running:
    poll()
    if app.searchPanel.isVisible and not app.searchPanel.inline and
       (not app.sidebarVisible or not app.showSearchPanel):
      let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
        addr app.buffers[app.currentBuffer].ed
      else:
        nil
      app.searchPanel.hide(ed)
      if app.focus == afSearch:
        app.focus = afEditor
    let now = getMonoTime()
    let delta = (now - lastFrameTime).inMilliSeconds.int
    lastFrameTime = now
    app.notificationManager.updateViewport(rect(0, 0, app.width, app.height))

    var layout = computeLayout(app.width, app.height, app.sidebarVisible, app.showTerminal, app.terminalHeight, app.sidebarWidth, app.aiPanelVisible, app.aiPanelWidth)
    var editorLayout = app.editorLayoutFor(layout.editor)

    var e = default Event
    var waitMs = if app.showSearchPanel and (app.searchPanel.workspaceSearchInProgress or
        app.searchPanel.workspaceSearchPending): 16 else: 500
    if app.gitPanelDirty and app.showGitPanel and app.sidebarVisible:
      let remaining = app.gitPanelRefreshDueTick - getTicks()
      waitMs = min(waitMs, max(1, remaining))
    if app.showTerminal and app.bottomPanelTab == "vterm" and app.vterm.isRunning():
      waitMs = min(waitMs, 16)
    discard waitEvent(e, waitMs, {WantTextInput})

    # Central authoritative input dispatch. Drain everything already queued
    # before painting so a burst of keystrokes produces one frame, not one per
    # intermediate KeyDown/TextInput/KeyUp event.
    var sawVisualEvent = e.kind != KeyUpEvent
    var evCount = 0
    var currentEv = e
    var dispatchAnother = true
    while dispatchAnother and evCount < 256:
      let isMouse = currentEv.kind in {MouseDownEvent, MouseMoveEvent, MouseUpEvent, MouseWheelEvent}
      if isMouse or app.interaction.hasActive:
        app.rootNode = buildNodeTree(app, layout)
      if app.dispatchInputEvent(currentEv, layout, editorLayout) or app.quitRequested:
        running = false
        break
      inc evCount
      if isMouse or currentEv.kind in {WindowResizeEvent, WindowMetricsEvent}:
        layout = computeLayout(app.width, app.height, app.sidebarVisible, app.showTerminal, app.terminalHeight, app.sidebarWidth, app.aiPanelVisible, app.aiPanelWidth)
        editorLayout = app.editorLayoutFor(layout.editor)
      if pollEvent(e, {WantTextInput}):
        currentEv = e
        if currentEv.kind != KeyUpEvent:
          sawVisualEvent = true
      else:
        dispatchAnother = false

    let compEvents = popImeCompositions()
    if compEvents.len > 0:
      sawVisualEvent = true
      if app.aiPanelVisible and app.focus == afAiPanel:
        for c in compEvents:
          app.aiPanel.handleComposition(c)
      else:
        app.aiPanel.handleComposition("")

    if not running:
      break
    if app.vterm.hasSession() and
       (not app.showTerminal or app.bottomPanelTab != "vterm"):
      discard app.vterm.poll()
    if not sawVisualEvent:
      continue

    app.rootNode = buildNodeTree(app, layout)
    layout = computeLayout(app.width, app.height, app.sidebarVisible, app.showTerminal, app.terminalHeight, app.sidebarWidth, app.aiPanelVisible, app.aiPanelWidth)
    editorLayout = app.editorLayoutFor(layout.editor)
    let sidebarBounds = layout.sidebar
    let inlineSearchVisible = app.searchPanel.isVisible and app.searchPanel.inline
    let inlineSearchBounds = app.inlineSearchBoundsFor(editorLayout)
    let editorBounds = app.paneEditorBounds(editorLayout, app.activePaneId)
    app.syncDocumentViews()
    app.stepWordIndex()
    let termBounds = layout.term
    let statusBounds = layout.status
    let termHeaderBounds = layout.termHeader
    let termContentBounds = rect(termBounds.x, termBounds.y + TerminalHeaderHeight, termBounds.w, max(0, termBounds.h - TerminalHeaderHeight))

    app.pollNavigationHistory()

    # Drawing
    # Background
    fillRect(rect(0, 0, app.width, app.height), currentTheme.getColor(tcBackground))

    # Title bar background
    fillRect(rect(0, 0, app.width, TopBarHeight), currentTheme.getColor(tcBackground))
    fillRect(rect(0, TopBarHeight - 1, app.width, 1), currentTheme.getColor(tcBorder))

    # Title bar buttons
    renderTitleBarButtons(app)

    # Editor groups render their own tab bars below the title bar.
    for paneEntry in editorLayout.panes:
      let bar = app.ensurePaneTabBar(paneEntry.paneId)
      bar.render(app.uiFont, app.paneTabsBounds(editorLayout, paneEntry.paneId))

    for splitEntry in editorLayout.splits:
      let b = splitEntry.bounds
      fillRect(rect(b.x, b.y, b.w, b.h), currentTheme.getColor(tcBorder))

    if inlineSearchVisible:
      let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
      app.searchPanel.renderInline(ed, inlineSearchBounds)

    # Debounced Git panel refresh after watcher/save/focus invalidation
    discard app.maybeRefreshGitPanel()

    if app.sidebarVisible and app.showOutlinePanel:
      app.pollOutlineSymbols()

    if app.aiThread != nil:
      app.aiThread.setRemoteApproval(app.remoteServer != nil and app.remoteServer.isRunning())
    app.pollRemoteBridge()
    if app.remoteDialog != nil and app.remoteDialog.isVisible:
      app.refreshRemoteDialog()

    # Sidebar
    if app.sidebarVisible:
      if app.showSearchPanel:
        app.searchPanel.pollWorkspaceSearch()
        let ed = if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len: addr app.buffers[app.currentBuffer].ed else: nil
        app.searchPanel.render(ed, sidebarBounds)
      elif app.showGitPanel:
        app.gitPanel.render(sidebarBounds, app.uiFont)
      elif app.showDebugPanel:
        # Sync breakpoints to debug sidebar
        app.debugSidebar.breakpoints = @[]
        for bp in app.breakpoints:
          app.debugSidebar.breakpoints.add(Breakpoint(path: bp.path, line: bp.line, enabled: bp.enabled))
        app.debugSidebar.render(sidebarBounds, app.uiFont)
      elif app.showOutlinePanel:
        app.outlinePanel.render(sidebarBounds, app.uiFont)
      else:
        app.fileExplorer.render(sidebarBounds, app.uiFont)

    # Right panel (AI)
    if app.aiPanelVisible:
      # Drop the input's focused (accent) border when focus is elsewhere.
      # While focus is on the panel, keep its finer input/messages state intact.
      if app.focus != afAiPanel:
        app.aiPanel.focused = false
      app.refreshAiContextChips()
      app.aiPanel.render(app.uiFont, layout.rightPanel)

    # Poll file watcher for changes
    let fileWatcherEvents = app.fileWatcher.pollEvents()
    if fileWatcherEvents.len > 0:
      app.markGitPanelDirty()
    for event in fileWatcherEvents:
      let path = event.path
      case event.kind
      of feCreated, feModified:
        if path.fileExists:
          app.handleWatchedFileModified(path)
        if path.dirExists or (path.parentDir.dirExists):
          app.fileExplorer.refresh()
      of feDeleted:
        let dirPath = path.parentDir
        if dirPath.dirExists:
          app.fileExplorer.refresh()

    # Auto-save dirty buffers after delay
    app.checkAutoSave()

    # Update bracket-match markers when cursor moves
    app.updateBracketMatchMarkers()

    # Hot-reload keybindings periodically
    app.reloadKeybindingsIfChanged()

    # Poll LSP responses
    if app.lspThread != nil:
      var responses: seq[LSPMessage] = @[]
      while true:
        let respOpt = app.lspThread.getResponse()
        if respOpt.isNone:
          break
        responses.add(respOpt.get())
      # Process lmkReady first so didOpen fires before any pending diagnostics
      var pending: seq[LSPMessage] = @[]
      for resp in responses:
        if resp.kind == lmkReady:
          app.lspStarting = false
          app.lspReadyTick = getTicks()
          stderr.writeLine("[app] LSP ready, notifying didOpen for all open " & app.lspLanguage & " buffers")
          var notifiedPaths: seq[string]
          for b in app.buffers:
            if languageIdFor(b.path) == app.lspLanguage and b.path notin notifiedPaths:
              app.lspThread.notifyDidOpen(b.path, b.ed.fullText())
              notifiedPaths.add(b.path)
        else:
          pending.add(resp)
      for resp in pending:
        stderr.writeLine("[app] LSP response: " & $resp.kind)
        case resp.kind
        of lmkError:
          app.lspStarting = false
          app.lspErrorMsg = resp.str1
          stderr.writeLine("[app] LSP error: " & resp.str1)
          discard app.notificationManager.error("LSP: " & resp.str1)
        of lmkReady:
          app.lspErrorMsg = ""
          discard  # already handled above
        of lmkHover:
          stderr.writeLine("[app] LSP response: lmkHover hasText=" & $resp.hoverText.isSome & " mouse=(" & $app.mouseX & "," & $app.mouseY & ") hoverMouse=(" & $app.hoverMouseX & "," & $app.hoverMouseY & ")")
          let hoverMatchesRequest = app.hoverRequestId >= 0 and
                                    resp.hoverReqId == app.hoverRequestId
          if not hoverMatchesRequest:
            stderr.writeLine("[app] ignoring stale hover response (respReqId=" & $resp.hoverReqId & ", expectedReqId=" & $app.hoverRequestId & ", respPath=" & resp.str1 & ")")
          elif resp.hoverText.isSome:
            # Only show if the mouse hasn't drifted too far from where the request was issued.
            # This avoids dropping the tooltip when the user jitters the mouse slightly
            # while the LSP response is in flight.
            let dx = abs(app.mouseX - app.hoverMouseX)
            let dy = abs(app.mouseY - app.hoverMouseY)
            if dx <= 40 and dy <= 40:
              stderr.writeLine("[app] showing tooltip, textLength=" & $resp.hoverText.get().len)
              app.tooltip.showTooltip(resp.hoverText.get(), app.mouseX, app.mouseY)
              app.hoverMouseX = app.mouseX
              app.hoverMouseY = app.mouseY
            else:
              stderr.writeLine("[app] tooltip rejected: mouse drifted dx=" & $dx & " dy=" & $dy)
            app.clearHoverState(clearPending = false)
          else:
            stderr.writeLine("[app] hover response is empty, hiding tooltip")
            if app.tooltip.visible:
              app.tooltip.hideTooltip()
            app.clearHoverState()
        of lmkDefinition:
          stderr.writeLine("[app] lmkDefinition received: locations=" & $resp.locations.len)
          for i, loc in resp.locations:
            stderr.writeLine("[app]   loc[" & $i & "] uri=" & loc.uri)
          app.showLocationPicker(resp.locations)
        of lmkFormat:
          stderr.writeLine("[app] lmkFormat received: edits=" & $resp.edits.len)
          if resp.edits.len > 0:
            var found = false
            for i in 0 ..< app.buffers.len:
              if app.buffers[i].path == resp.str1:
                app.applyLspEditsToBuffer(i, resp.edits)
                found = true
                break
            if found:
              app.updateTitle()
              app.updateStatus()
              discard app.notificationManager.info("Document formatted")
            else:
              discard app.notificationManager.warning("Format response for closed buffer")
        of lmkRename:
          stderr.writeLine("[app] lmkRename received: changes=" & $resp.workspaceEdit.changes.len)
          var applied = 0
          for uri, edits in resp.workspaceEdit.changes:
            let path = decodeFileUri(uri)
            var idx = -1
            for i in 0 ..< app.buffers.len:
              if app.buffers[i].path == path:
                idx = i
                break
            if idx < 0 and fileExists(path):
              idx = app.openBuffer(path)
            if idx >= 0:
              app.applyLspEditsToBuffer(idx, edits)
              inc applied
          if applied > 0:
            app.updateTitle()
            app.updateStatus()
            discard app.notificationManager.info("Renamed symbol in " & $applied & " file(s)")
          else:
            discard app.notificationManager.info("No rename changes applied")
        of lmkReferences:
          stderr.writeLine("[app] lmkReferences received: locations=" & $resp.locations.len)
          if resp.locations.len > 0:
            app.showLocationPicker(resp.locations)
          else:
            discard app.notificationManager.info("No references found")
        of lmkDocumentSymbols:
          stderr.writeLine("[app] lmkDocumentSymbols received: symbols=" & $resp.symbols.len)
          if resp.int1 == 1 and resp.str1 == app.outlinePanel.path:
            app.outlinePanel.setSymbols(resp.str1, resp.symbols)
            if resp.symbols.len == 0:
              app.outlinePanel.message = "No symbols found"
          elif resp.symbols.len > 0:
            app.showSymbolPicker(resp.str1, resp.symbols)
          else:
            discard app.notificationManager.info("No symbols found")
        of lmkWorkspaceSymbols:
          stderr.writeLine("[app] lmkWorkspaceSymbols received: symbols=" & $resp.symbols.len)
          if resp.symbols.len > 0:
            app.showSymbolPicker("", resp.symbols)
          else:
            discard app.notificationManager.info("No workspace symbols found")
        of lmkDiagnostics:
          stderr.writeLine("[app] lmkDiagnostics received")
          try:
            app.handleDiagnostics(resp.jsonData)
          except CatchableError as e:
            stderr.writeLine("[app] handleDiagnostics error: " & e.msg)
        of lmkShowMessage:
          case resp.int1
          of 1: discard app.notificationManager.error(resp.str1)
          of 2: discard app.notificationManager.warning(resp.str1)
          else: discard app.notificationManager.info(resp.str1)
        else:
          discard

    # Poll DAP responses
    while app.dapThread != nil:
      let respOpt = app.dapThread.getResponse()
      if respOpt.isNone:
        break
      let resp = respOpt.get()
      stderr.writeLine("[app] DAP response: " & $resp.kind)
      case resp.kind
      of dmkReady:
        app.debugState = dssReady
        stderr.writeLine("[app] DAP ready")
        if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
          let b = app.buffers[app.currentBuffer]
          if b.path.len > 0:
            var lines: seq[int] = @[]
            for bp in app.breakpoints:
              if bp.path == b.path and bp.enabled:
                lines.add(bp.line.toDAPLine())
            app.dapThread.requestSetBreakpoints(b.path, lines)
            app.dapThread.requestLaunch(b.path.changeFileExt(""), cwd = b.path.parentDir, stopOnEntry = false)
            app.dapThread.requestConfigurationDone()
      of dmkRunning:
        app.debugState = dssRunning
      of dmkError:
        app.debugState = dssError
        stderr.writeLine("[app] DAP error: " & resp.str1)
        discard app.notificationManager.error("DAP: " & resp.str1)
        if app.dapThread != nil:
          app.dapThread.shutdown()
          app.dapThread = nil
        app.debugStopThreadId = 0
      of dmkStopped:
        app.debugState = dssStopped
        app.debugStopThreadId = resp.int1
        stderr.writeLine("[app] DAP stopped: reason=" & resp.str1 & " threadId=" & $resp.int1)
        app.debugPanel.clearVariables()
        if app.dapThread != nil and app.dapThread.isReady.load(moAcquire) and resp.int1 > 0:
          app.dapThread.requestStackTrace(resp.int1)
        # Try to navigate to stop location if description contains path:line
        if resp.str2.len > 0:
          app.debugPanel.addOutput("Stopped: " & resp.str1 & " - " & resp.str2)
        else:
          app.debugPanel.addOutput("Stopped: " & resp.str1)
      of dmkOutput:
        app.debugPanel.addOutput(resp.str2)
      of dmkTerminated:
        app.debugState = dssTerminated
        app.debugStopThreadId = 0
        app.debugPanel.addOutput("Debug session terminated")
        if app.dapThread != nil:
          app.dapThread.shutdown()
          app.dapThread = nil
      of dmkStackTraceResponse:
        let frames = parseStackFrames(resp.jsonData)
        app.debugPanel.frames = frames
        # Sync frames to debug sidebar
        app.debugSidebar.frames = frames
        # Auto-navigate to top frame
        if frames.len > 0 and frames[0].source.len > 0:
          let idx = app.openBuffer(frames[0].source)
          if idx >= 0 and app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
            app.buffers[app.currentBuffer].ed.gotoLine(frames[0].line, frames[0].column)
        # Request scopes for the top stack frame so variables can be shown
        if frames.len > 0 and app.dapThread != nil and app.dapThread.isReady.load(moAcquire):
          app.dapThread.requestScopes(frames[0].id)
      of dmkScopesResponse:
        let scopes = parseScopes(resp.jsonData)
        app.debugPanel.clearVariables()
        app.debugPanel.addScopes(scopes)
        # Automatically expand scopes and request their variables
        for scopeNode in app.debugPanel.varNodes:
          scopeNode.expanded = true
          if scopeNode.variablesReference > 0 and app.dapThread != nil and app.dapThread.isReady.load(moAcquire):
            scopeNode.loading = true
            app.dapThread.requestVariables(scopeNode.variablesReference)
      of dmkVariablesResponse:
        let variables = parseVariables(resp.jsonData)
        app.debugPanel.addVariables(resp.int1, variables)
      of dmkSetVariableResponse:
        if resp.jsonData.hasKey("success") and not resp.jsonData["success"].getBool():
          let msg = if resp.jsonData.hasKey("message"): resp.jsonData["message"].getStr() else: "set variable failed"
          app.debugPanel.addOutput("Error: " & msg)
        else:
          # Refresh the parent scope so the new value is reflected.
          if app.dapThread != nil and app.dapThread.isReady.load(moAcquire) and resp.int1 > 0:
            app.dapThread.requestVariables(resp.int1)
      of dmkEvaluateResponse:
        if resp.jsonData.hasKey("success") and not resp.jsonData["success"].getBool():
          let msg = if resp.jsonData.hasKey("message"): resp.jsonData["message"].getStr() else: "evaluate failed"
          app.debugPanel.addOutput("Error: " & msg)
        elif resp.jsonData.hasKey("body"):
          let body = resp.jsonData["body"]
          let val = if body.hasKey("result"): body["result"].getStr() else: ""
          let typ = if body.hasKey("type"): body["type"].getStr() else: ""
          var line = val
          if typ.len > 0:
            line.add("  (")
            line.add(typ)
            line.add(")")
          app.debugPanel.addOutput(line)
        else:
          app.debugPanel.addOutput("evaluate returned empty response")
      else:
        discard
      # Sync debug panel state to sidebar
      app.debugSidebar.state = app.debugPanel.state

    # Poll AI responses
    while app.aiThread != nil:
      let respOpt = app.aiThread.getResponse()
      if respOpt.isNone:
        break
      let resp = respOpt.get()
      case resp.kind
      of amkReady:
        stderr.writeLine("[app] AI thread ready")
      of amkResponseChunk:
        app.aiPanel.appendText(resp.text)
        pushAiToRemote(app, %*{"type": "ai.chunk", "text": resp.text})
      of amkResponseDone:
        app.aiPanel.finalizeMessage()
        pushAiToRemote(app, %*{"type": "ai.done"})
      of amkThinking:
        app.aiPanel.appendThinking(resp.text)
        pushAiToRemote(app, %*{"type": "ai.thought", "text": resp.text})
      of amkToolCall:
        if resp.toolTitle.len > 0 or resp.toolOutput.len > 0:
          var line = resp.toolTitle
          if resp.toolStatus.len > 0:
            line &= (if line.len > 0: " " else: "") & "[" & resp.toolStatus & "]"
          app.aiPanel.appendThinking(line & "\n")
        pushAiToRemote(app, %*{"type": "ai.tool", "id": resp.toolCallId,
          "title": resp.toolTitle, "kind": resp.toolKind,
          "status": resp.toolStatus, "output": resp.toolOutput})
      of amkPlan:
        pushAiToRemote(app, %*{"type": "ai.plan", "text": resp.text})
      of amkPermissionRequest:
        var permOpts = newJArray()
        try:
          permOpts = parseJson(resp.text)
        except CatchableError:
          discard
        pushAiToRemote(app, %*{"type": "ai.permission", "permId": resp.permId,
          "title": resp.toolTitle, "detail": resp.permDetail, "kind": resp.toolKind,
          "options": permOpts})
        if app.modelSelectDialog != nil and permOpts.kind == JArray and permOpts.len > 0:
          var pairs: seq[tuple[value, label: string]] = @[]
          for opt in permOpts:
            pairs.add((opt.getOrDefault("optionId").getStr(), opt.getOrDefault("name").getStr()))
          let pid = resp.permId
          app.modelSelectDialog.onSelectAcpModel = proc(optionId: string) =
            if app.aiThread != nil:
              app.aiThread.replyPermission(pid, optionId)
          app.modelSelectDialog.onDismissed = proc(tag: int) =
            if app.aiThread != nil:
              app.aiThread.replyPermission(tag, "")
          app.modelSelectDialog.showPermission("Permission: " & resp.toolTitle,
            resp.permDetail, pid, pairs)
          app.modelSelectDialog.centerOnScreen(app.width, app.height)
          discard app.interaction.consume()
      of amkPermissionDone:
        if app.modelSelectDialog != nil and app.modelSelectDialog.isVisible and
           app.modelSelectDialog.permissionMode and
           app.modelSelectDialog.contextTag == resp.permId:
          app.modelSelectDialog.hide()
        pushAiToRemote(app, %*{"type": "ai.permissionDone", "permId": resp.permId,
          "optionId": resp.text})
      of amkModesChanged:
        app.acpModes = resp.modeOptions
        app.acpCurrentModeId = resp.text
        if resp.text.len > 0:
          app.aiPanel.planMode = resp.text.toLowerAscii().contains("plan")
        pushAgentModel(app)
      of amkModeChanged:
        app.acpCurrentModeId = resp.text
        app.aiPanel.planMode = resp.text.toLowerAscii().contains("plan")
        pushAgentModel(app)
      of amkCommandsChanged:
        app.acpCommandsJson = resp.text
        var cmdArr = newJArray()
        try:
          cmdArr = parseJson(resp.text)
        except CatchableError:
          discard
        pushAiToRemote(app, %*{"type": "ai.commands", "commands": cmdArr})
      of amkUsageUpdate:
        app.acpUsageText = resp.text
        pushAiToRemote(app, %*{"type": "ai.usage", "text": resp.text})
      of amkFileChanged:
        let path = resp.text
        stderr.writeLine("[app] AI changed file: " & path)
        for i, b in app.buffers:
          if b.path == path:
            if b.ed.changed:
              discard app.notificationManager.warning("AI modified " & extractFilename(path) & " 锟?reload skipped (unsaved changes)")
            else:
              discard app.reloadBufferFromDisk(i, path)
            break
        app.fileExplorer.refresh()
      of amkCancel:
        app.aiPanel.finalizeMessage()
        app.aiPanel.isStreaming = false
        pushAiToRemote(app, %*{"type": "ai.done"})
      of amkModelsChanged:
        app.acpModelOptions = resp.modelOptions
        app.acpModelConfigId = resp.configId
        app.acpCurrentModelValue = resp.text
        app.acpModelsReported = true
        app.refreshAiIdentity()
        pushAgentModel(app)
        if app.pendingAcpModelPicker:
          app.pendingAcpModelPicker = false
          app.showAcpModelDialog()
      of amkModelChanged:
        app.acpCurrentModelValue = resp.text
        app.refreshAiIdentity()
        pushAgentModel(app)
      of amkModelError:
        app.pendingAcpModelPicker = false
        discard app.notificationManager.error(resp.error)
      of amkTurnError:
        stderr.writeLine("[app] AI turn error: " & resp.error)
        app.aiPanel.appendText("Error: " & resp.error)
        app.aiPanel.finalizeMessage()
        discard app.notificationManager.error("AI: " & resp.error)
        pushAiToRemote(app, %*{"type": "ai.error", "message": resp.error})
        pushAiToRemote(app, %*{"type": "ai.done"})
      of amkError:
        stderr.writeLine("[app] AI error: " & resp.error)
        app.aiPanel.appendText("Error: " & resp.error)
        app.aiPanel.finalizeMessage()
        app.aiPanel.isStreaming = false
        pushAiToRemote(app, %*{"type": "ai.error", "message": resp.error})
        pushAiToRemote(app, %*{"type": "ai.done"})
        discard app.notificationManager.error("AI: " & resp.error)
        # Thread has exited or is unusable; clear it so the next send creates a fresh one.
        app.aiThread = nil
        app.acpModelOptions = @[]
        app.acpModelConfigId = ""
        app.acpCurrentModelValue = ""
        app.acpModelsReported = false
        app.pendingAcpModelPicker = false
        app.refreshAiIdentity()
      else:
        discard

    for paneEntry in editorLayout.panes:
      app.renderEditorPane(paneEntry, editorLayout)
    app.finishEditorInput(editorLayout)

    if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len:
      let cb = app.buffers[app.currentBuffer]
      if not cb.isImage and cb.diffPath.len == 0 and cb.mdPreview == nil:
        app.comp.draw(app.words, cb.ed, editorBounds,
                      app.focus == afEditor and app.screen == asWorkspace)

    # Delayed hover trigger
    if app.lspThread != nil and app.lspThread.isReady.load(moAcquire) and app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len and app.buffers[app.currentBuffer].path.len > 0 and
       getTicks() >= app.hoverPendingTick:
      let idx = app.currentBuffer
      let lang = languageIdFor(app.buffers[idx].path)
      if lang == app.lspLanguage and app.lspServerForLanguage(lang).len > 0:
        stderr.writeLine("[app] hover trigger fired: pos=" & $app.hoverPendingPos & " line=" & $app.hoverPendingLine & " col=" & $app.hoverPendingCol & " mouse=(" & $app.mouseX & "," & $app.mouseY & ")")
        app.lspThread.cancelHover()
        inc app.hoverNextRequestId
        app.lspThread.requestHover(app.buffers[idx].path, app.hoverPendingLine, app.hoverPendingCol, app.hoverNextRequestId)
        app.hoverRequestId = app.hoverNextRequestId
        app.hoverRequestPos = app.hoverPendingPos
        app.hoverRequestPath = app.buffers[idx].path
        app.hoverMouseX = app.mouseX
        app.hoverMouseY = app.mouseY
      else:
        app.clearPendingHover()
      app.hoverPendingTick = high(int)

    # Status bar
    app.updateStatus()
    app.statusBar.activeRightIndex =
      if app.showTerminal and app.bottomPanelTab in ["terminal", "vterm"]:
        app.statusBar.terminalIndex
      else:
        -1
    app.statusBar.render(app.statusFont, statusBounds)

    # Terminal / Problems bottom panel
    if app.showTerminal:
      # Panel border
      let borderC = currentTheme.getColor(tcBorder)
      fillRect(rect(termBounds.x, termBounds.y, termBounds.w, 1), borderC)
      fillRect(rect(termBounds.x, termBounds.y + termBounds.h - 1, termBounds.w, 1), borderC)
      fillRect(rect(termBounds.x, termBounds.y, 1, termBounds.h), borderC)
      fillRect(rect(termBounds.x + termBounds.w - 1, termBounds.y, 1, termBounds.h), borderC)

      # Focus border around entire panel
      if app.focus == afTerminal:
        let accentC = currentTheme.getColor(tcAccent)
        fillRect(rect(termBounds.x, termBounds.y, termBounds.w, 1), accentC)
        fillRect(rect(termBounds.x, termBounds.y + termBounds.h - 1, termBounds.w, 1), accentC)
        fillRect(rect(termBounds.x, termBounds.y, 1, termBounds.h), accentC)
        fillRect(rect(termBounds.x + termBounds.w - 1, termBounds.y, 1, termBounds.h), accentC)

      # Tab strip header
      let tabStripBounds = termHeaderBounds
      fillRect(tabStripBounds, currentTheme.getColor(tcSurface))
      fillRect(rect(tabStripBounds.x, tabStripBounds.y, tabStripBounds.w, 1), borderC)
      fillRect(rect(tabStripBounds.x, tabStripBounds.y + tabStripBounds.h - 1, tabStripBounds.w, 1), borderC)

      # Fixed tabs Problems / Terminal / Debug; extra terminal sessions after Debug
      let accentC = currentTheme.getColor(tcAccent)
      let fm = app.uiFont.getFontMetrics()
      let textY = tabStripBounds.y + (tabStripBounds.h - fm.lineHeight) div 2
      let strip = app.bottomTabStrip(tabStripBounds)
      template drawBottomTab(r: coords.Rect; label: string; isActive: bool) =
        if isActive:
          fillRect(r, currentTheme.getColor(tcBackground))
          fillRect(rect(r.x, r.y + r.h - 2, r.w, 2), accentC)
        discard drawText(app.uiFont, r.x + 8, textY, label,
                         currentTheme.getColor(tcText), color(0, 0, 0, 0))

      drawBottomTab(strip.problemsRect, "Problems", app.bottomPanelTab == "problems")
      drawBottomTab(strip.termRect, "Terminal",
                    app.bottomPanelTab == "terminal" and app.activeTerm == 0)
      let dotsY = tabStripBounds.y + (tabStripBounds.h - 3) div 2
      for i in 0..2:
        fillRect(rect(strip.dotsRect.x + 7 + i * 5, dotsY, 3, 3),
                 currentTheme.getColor(tcTextSecondary))
      drawBottomTab(strip.debugRect, "Debug", app.bottomPanelTab == "debug")
      drawBottomTab(strip.vtermRect, "PTY", app.bottomPanelTab == "vterm")

      for i, r in strip.extraSessionRects:
        let si = i + 1
        drawBottomTab(r, "Term " & $app.termNums[si],
                      app.bottomPanelTab == "terminal" and si == app.activeTerm)
        discard drawText(app.uiFont, r.x + r.w - 14, textY, "×",
                         currentTheme.getColor(tcTextSecondary), color(0, 0, 0, 0))

      # Close button on the right; the empty header between chips and close
      # stays a drag handle for resizing the panel.
      discard drawText(app.uiFont, tabStripBounds.x + tabStripBounds.w - 20, textY,
                       "×", currentTheme.getColor(tcTextSecondary), color(0, 0, 0, 0))

      # Content area
      if app.bottomPanelTab == "problems":
        app.diagPanel.render(termContentBounds, app.font, app.uiFont)
      elif app.bottomPanelTab == "debug":
        app.debugPanel.render(termContentBounds, app.font, app.uiFont)
      elif app.bottomPanelTab == "vterm":
        app.vterm.render(termContentBounds, app.focus == afTerminal, app.term.cwd)
      else:
        # Terminal content
        app.term.render(termContentBounds, app.focus == afTerminal)
        app.finishTerminalInput(layout)
    # Welcome screen (behind overlays)
    if app.screen == asWelcome:
      app.welcomeScreen.render(app.width, app.height, app.uiFont)

    # Overlays (in z-order)
    if app.themeSelector.isVisible:
      app.themeSelector.render(app.uiFont, rect(0, 0, app.width, app.height))
    if app.locationPicker.isVisible:
      app.locationPicker.render(app.uiFont, rect(0, 0, app.width, app.height))
    if app.commandPalette.isVisible:
      app.commandPalette.render(app.uiFont, rect(0, 0, app.width, app.height))
    app.dialogManager.render(app.width, app.height)
    app.inputDialog.render(app.width, app.height)
    app.modelSelectDialog.render(app.width, app.height)
    app.remoteDialog.render(app.width, app.height)
    app.contextMenu.render()
    app.lspMenu.render()
    app.branchMenu.render()
    app.notificationManager.update(delta)
    app.notificationManager.render()
    if app.tooltip.visible:
      app.tooltip.render(app.tooltipFont, app.width, app.height)

    refresh()

    if screenshotPath.len > 0 and not screenshotTaken and
       (getMonoTime() - runStart).inMilliSeconds.int >= screenshotDelayMs:
      screenshotTaken = true
      let bg = currentTheme.getColor(tcBackground)
      let darkTitlebar = bg.r < 128 and bg.g < 128 and bg.b < 128
      if captureWindowPng(screenshotPath, darkTitlebar):
        stderr.writeLine("[app] screenshot saved: " & screenshotPath)
      else:
        stderr.writeLine("[app] screenshot failed: " & screenshotPath)
      running = false

proc cleanup*(app: App) =
  if app.remoteServer != nil:
    app.remoteServer.stop()
  closeWatcher(app.fileWatcher)
  stopAccessingAllSecurityScopedResources()
  if app.aiThread != nil:
    app.aiThread.shutdown()
  if app.lspThread != nil:
    app.lspThread.shutdown()
  if app.dapThread != nil:
    app.dapThread.shutdown()
  for i in 0 ..< app.terms.len:
    app.terms[i].shutdown()
  app.vterm.shutdown()
  closeFont(app.font)
  if app.uiFont != app.font:
    closeFont(app.uiFont)
  if app.termFont != app.font:
    closeFont(app.termFont)
  if app.statusFont != app.font and app.statusFont != app.uiFont:
    closeFont(app.statusFont)
  if app.tooltipFont != app.font:
    closeFont(app.tooltipFont)
  shutdown()
