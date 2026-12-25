## App-level interaction tests: capture lifecycle, cancel on focus loss/Escape,
## centralized hit testing and cursor resolution.
include ../src/app/app
import ../src/core/config as config
import uirelays/screen as uiscreen
import uirelays/coords as uicoords
from pixie import newImage, rgbx, writeFile

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var app = createApp(config.defaultConfig())
initCommands(app)
const LineH = 16
fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: LineH)
    Font(1),
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 12, descent: 4, lineHeight: LineH),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * 8, h: LineH),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: uiscreen.Color): TextExtent =
    TextExtent(w: text.len * 8, h: LineH))
app.font = Font(1)
app.screen = asWorkspace
app.statusBar = newStatusBar()
app.gitPanel = newGitPanel()
app.diagPanel = newDiagnosticsPanel()
app.searchPanel = newSearchPanel(Font(0), FontMetrics(), app.config)
app.tooltip = newTooltip()
app.sidebarVisible = false
app.showTerminal = false
app.aiPanelVisible = false
app.width = 800
app.height = 600

var ed = createSynEdit(app.font)
ed.setText("hello world\nsecond line")
let idx = app.addAppBuffer(Buffer(documentId: -1, ed: ed, path: "test.nim"))
app.currentBuffer = idx
app.focus = afEditor

let layout = computeLayout(app.width, app.height, app.sidebarVisible,
                           app.showTerminal, app.terminalHeight,
                           app.sidebarWidth, app.aiPanelVisible,
                           app.aiPanelWidth)
let editorLayout = app.editorLayoutFor(layout.editor)
let bounds = app.paneEditorBounds(editorLayout, 0)

var gLastCursor = curDefault
windowRelays.setCursor = proc(c: CursorKind) = gLastCursor = c

# Cursor resolution: text is an I-beam, line-number/gutter is default.
app.buffers[idx].ed.showLineNumbers = true
app.rootNode = buildNodeTree(app, layout)
let textX = bounds.x + app.buffers[idx].ed.padding.x + app.buffers[idx].ed.spaceForLines() + 4
discard app.dispatchInputEvent(Event(kind: MouseMoveEvent,
  x: textX + 2, y: bounds.y + app.buffers[idx].ed.padding.y + 2),
  layout, editorLayout)
check(gLastCursor == curIbeam, "text hover resolves I-beam cursor")
check(app.interaction.hover.hit.valid and
      app.interaction.hover.hit.target.kind == hkEditorText,
      "hover target is editor text")
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseMoveEvent,
  x: bounds.x + 1, y: bounds.y + app.buffers[idx].ed.padding.y + 2),
  layout, editorLayout)
check(gLastCursor == curDefault, "line-number hover resolves default cursor")

# Pointer press starts a captured interaction and remains captured when the
# pointer leaves the editor.
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: textX + 2,
  y: bounds.y + app.buffers[idx].ed.padding.y + 2, button: LeftButton, clicks: 1),
  layout, editorLayout)
check(app.interaction.hasActive and
      app.interaction.active.kind == ikEditorSelect and
      app.interaction.active.ownerId == "editor-0" and
      app.interaction.active.paneId == 0,
      "mouse down starts captured editor selection")
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseMoveEvent, x: 780, y: 580),
                               layout, editorLayout)
check(app.interaction.hasActive and
      app.interaction.active.state == isDragging and
      app.interaction.active.ownerId == "editor-0",
      "pointer leaving the editor keeps the interaction captured")
check(app.interaction.active.cursor == curIbeam,
      "active interaction owns cursor while captured")

# End releases capture even when the pointer is outside the original target.
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseUpEvent, x: 780, y: 580,
  button: LeftButton), layout, editorLayout)
check(not app.interaction.hasActive, "mouse up anywhere ends the interaction")
check(LeftButton notin app.interaction.pointer.pressed,
      "mouse up releases the button state")

# Dragging selection after mouse-down updates when the frame renders; mouse-up
# finishes the captured interaction.
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: textX + 2,
  y: bounds.y + app.buffers[idx].ed.padding.y + 2, button: LeftButton, clicks: 1),
  layout, editorLayout)
app.renderEditorPane(editorLayout.panes[0], editorLayout)
app.finishEditorInput(editorLayout)
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseMoveEvent,
  x: textX + 40, y: bounds.y + app.buffers[idx].ed.padding.y + 2),
  layout, editorLayout)
app.renderEditorPane(editorLayout.panes[0], editorLayout)
app.finishEditorInput(editorLayout)
check(app.buffers[idx].ed.getSelectedText().len > 0,
      "captured drag updates editor selection after render")
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseUpEvent, x: textX + 40,
  y: bounds.y + app.buffers[idx].ed.padding.y + 2, button: LeftButton),
  layout, editorLayout)
check(not app.interaction.hasActive, "mouse up finishes editor drag")

# Focus loss cancels an active interaction and clears pointer state.
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: textX + 2,
  y: bounds.y + app.buffers[idx].ed.padding.y + 2, button: LeftButton, clicks: 1),
  layout, editorLayout)
check(app.interaction.hasActive, "second press starts active interaction")
discard app.dispatchInputEvent(Event(kind: WindowFocusLostEvent), layout, editorLayout)
check(not app.interaction.hasActive and app.interaction.pointer.pressed == {},
      "focus loss cancels active interaction and clears pressed buttons")
check(gLastCursor == curDefault, "focus loss restores default cursor")

# Escape cancels an active resize interaction.
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: bounds.x + 10,
  y: bounds.y + 5, button: LeftButton, clicks: 1), layout, editorLayout)
check(app.interaction.hasActive, "editor press active before cancel")
app.cancelActiveInteraction()
check(app.interaction.beginInteraction(ikResizeTerminal, "terminalHeader",
  LeftButton, point(10, 10), curSizeNS, startValue = app.terminalHeight),
  "resize interaction starts")
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: KeyDownEvent, key: KeyEsc, mods: {}),
                               layout, editorLayout)
check(not app.interaction.hasActive, "Escape cancels active interaction")

# LSP status uses a colored dot instead of a hover tooltip.
app.statusFont = app.font
app.lspServer = "minlsp"
app.statusBar.rightSections = @["LSP: minlsp", "DBG: off", "AI"]
app.statusBar.rightIcons = newSeq[IconId](3)
app.statusBar.rightColors = @[]
app.statusBar.lspIndex = 0
app.statusBar.lspStatusColor = uiscreen.Color(r: 80, g: 180, b: 100, a: 255)
app.statusBar.render(app.statusFont, layout.status)
check(app.lspStatusString() == "LSP: minlsp",
      "LSP status text keeps the server name")
let lspBounds = app.sectionBoundsAtIndex(layout.status, 0)
app.rootNode = buildNodeTree(app, layout)
discard app.dispatchInputEvent(Event(kind: MouseMoveEvent,
  x: lspBounds.x + 4, y: lspBounds.y + 4), layout, editorLayout)
check(not app.tooltip.visible, "hovering LSP status does not show a tooltip")

# Status bar terminal button opens/focuses the terminal and toggles it closed.
app.statusBar = newStatusBar()
app.statusBar.rightSections = @["AI", ""]
app.statusBar.rightIcons = @[iiSparkle, iiTerminal]
app.statusBar.rightColors = @[uiscreen.color(0, 0, 0, 0), uiscreen.color(0, 0, 0, 0)]
app.statusBar.rightCompact = @[false, true]
app.statusBar.aiIndex = 0
app.statusBar.terminalIndex = 1
app.showTerminal = false
app.bottomPanelTab = "problems"
app.focus = afEditor
let closedLayout = computeLayout(app.width, app.height, app.sidebarVisible,
                                 app.showTerminal, app.terminalHeight,
                                 app.sidebarWidth, app.aiPanelVisible,
                                 app.aiPanelWidth)
app.statusBar.render(app.statusFont, closedLayout.status)
let termBounds = app.terminalSectionBounds(closedLayout.status)
check(termBounds.w > 0, "terminal status icon has clickable bounds")
app.rootNode = buildNodeTree(app, closedLayout)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent,
  x: termBounds.x + termBounds.w div 2,
  y: termBounds.y + termBounds.h div 2,
  button: LeftButton, clicks: 1), closedLayout,
  app.editorLayoutFor(closedLayout.editor))
check(app.showTerminal, "terminal status icon shows the bottom panel")
check(app.bottomPanelTab == "terminal", "terminal status icon selects the terminal tab")
check(app.focus == afTerminal, "terminal status icon focuses the terminal")

let openLayout = computeLayout(app.width, app.height, app.sidebarVisible,
                               app.showTerminal, app.terminalHeight,
                               app.sidebarWidth, app.aiPanelVisible,
                               app.aiPanelWidth)
app.statusBar.render(app.statusFont, openLayout.status)
let openTermBounds = app.terminalSectionBounds(openLayout.status)
app.rootNode = buildNodeTree(app, openLayout)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent,
  x: openTermBounds.x + openTermBounds.w div 2,
  y: openTermBounds.y + openTermBounds.h div 2,
  button: LeftButton, clicks: 1), openLayout,
  app.editorLayoutFor(openLayout.editor))
check(not app.showTerminal, "clicking terminal icon again hides the bottom panel")
check(app.focus == afEditor, "closing terminal returns focus to editor")

# Image previews decode without uirelays file image relays and render through
# the raw-pixel relay (the Linux path).
let previewPath = getTempDir() / "drift_test_app_preview.png"
block:
  let img = newImage(4, 2)
  for i in 0 ..< img.data.len:
    img.data[i] = rgbx(10, 20, 30, 255)
  writeFile(img, previewPath)
  var previewW, previewH: int
  var previewFormat = uiscreen.RGBAFormat.rgbOpaque
  var previewCalls = 0
  drawRelays.drawRGBA =
    proc (pixels: ptr UncheckedArray[uint32]; w, h: int;
          dst: uicoords.Rect; format: uiscreen.RGBAFormat): bool =
      inc previewCalls
      previewW = w
      previewH = h
      previewFormat = format
      true
  let previewIdx = app.openBuffer(previewPath)
  check(previewIdx >= 0 and app.buffers[previewIdx].isImage,
        "png opens as image buffer without uirelays loadImage")
  check(app.buffers[previewIdx].image != nil and
        app.buffers[previewIdx].imageWidth == 4 and
        app.buffers[previewIdx].imageHeight == 2,
        "image buffer carries decoded pixels and dimensions")
  let imageLayout = computeLayout(app.width, app.height, app.sidebarVisible,
                                  app.showTerminal, app.terminalHeight,
                                  app.sidebarWidth, app.aiPanelVisible,
                                  app.aiPanelWidth)
  let imageEditorLayout = app.editorLayoutFor(imageLayout.editor)
  app.renderEditorPane(imageEditorLayout.panes[0], imageEditorLayout)
  check(previewCalls == 1 and previewW == 4 and previewH == 2,
        "image preview draws decoded pixels through drawRGBA")
  check(previewFormat == uiscreen.RGBAFormat.argbPremultiplied,
        "image preview passes premultiplied ARGB pixels")
  if fileExists(previewPath): removeFile(previewPath)

# --- AI composer shortcut gating, drag capture and context menu (#54/#56) -----
block:
  app.uiFont = app.font
  if app.contextMenu == nil:
    app.contextMenu = newContextMenu(app.uiFont)
  app.aiPanelVisible = true
  let aiLayout = computeLayout(app.width, app.height, app.sidebarVisible,
                               app.showTerminal, app.terminalHeight,
                               app.sidebarWidth, app.aiPanelVisible,
                               app.aiPanelWidth)
  let aiEditorLayout = app.editorLayoutFor(aiLayout.editor)
  let aiBounds = aiLayout.rightPanel

  # Editor edit history: one undoable insertion.
  app.currentBuffer = idx
  app.buffers[idx].ed.setText("hello world\nsecond line")
  app.buffers[idx].ed.insertText("X")
  let editorAfterInsert = app.buffers[idx].ed.fullText()

  # Typing goes to the composer; Ctrl+Z must undo the composer, not the editor.
  app.aiPanel.clearChat()
  app.aiPanel.inputText = ""
  app.aiPanel.cursorPos = 0
  app.aiPanel.selectionStart = 0
  app.aiPanel.selectionEnd = 0
  app.aiPanel.focused = true
  app.aiPanel.render(app.uiFont, aiBounds)
  app.focus = afAiPanel
  app.rootNode = buildNodeTree(app, aiLayout)
  var te = Event(kind: TextInputEvent)
  te.text[0] = 'a'
  discard app.dispatchInputEvent(te, aiLayout, aiEditorLayout)
  check(app.aiPanel.inputText == "a", "typing goes to the focused composer")
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: KeyDownEvent, key: KeyZ,
    mods: {CtrlPressed}), aiLayout, aiEditorLayout)
  check(app.aiPanel.inputText == "", "Ctrl+Z undoes composer input")
  check(app.buffers[idx].ed.fullText() == editorAfterInsert,
        "Ctrl+Z does not undo the editor buffer while composer is focused")

  # Ctrl+Shift+K is an editor command; it must not delete lines while the
  # composer (or another panel) is focused.
  let editorBeforeCut = app.buffers[idx].ed.fullText()
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: KeyDownEvent, key: KeyK,
    mods: {CtrlPressed, ShiftPressed}), aiLayout, aiEditorLayout)
  check(app.buffers[idx].ed.fullText() == editorBeforeCut,
        "editor line command does not leak to the editor while composer is focused")

  # Editor shortcuts still work when the editor has focus.
  app.focus = afEditor
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: KeyDownEvent, key: KeyZ,
    mods: {CtrlPressed}), aiLayout, aiEditorLayout)
  check(app.buffers[idx].ed.fullText() == "hello world\nsecond line",
        "Ctrl+Z still undoes the editor when editor is focused")

  # edit.* commands are gated on editor focus for every other panel.
  app.buffers[idx].ed.insertText("Q")
  let editorBeforeGated = app.buffers[idx].ed.fullText()
  app.focus = afFiles
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: KeyDownEvent, key: KeyZ,
    mods: {CtrlPressed}), aiLayout, aiEditorLayout)
  check(app.buffers[idx].ed.fullText() == editorBeforeGated,
        "edit.undo is gated to editor focus")

  # Drag selection in the composer captures the pointer at app level.
  app.aiPanel.inputText = "hello world\nsecond line"
  app.aiPanel.cursorPos = 0
  app.aiPanel.selectionStart = 0
  app.aiPanel.selectionEnd = 0
  app.aiPanel.focused = false
  app.focus = afEditor
  app.aiPanel.render(app.uiFont, aiBounds)
  let field = app.aiPanel.inputFieldBounds(aiBounds)
  let ox = field.x + 8
  let oy = field.y + 8
  app.contextMenu.hide()
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: ox + 5 * 8,
    y: oy + 2, button: LeftButton, clicks: 1), aiLayout, aiEditorLayout)
  check(app.focus == afAiPanel, "clicking the composer focuses the AI panel")
  check(app.interaction.hasActive and
        app.interaction.active.kind == ikWidgetDrag and
        app.interaction.active.ownerId == "aiPanel",
        "composer click starts a captured pointer interaction")
  check(app.aiPanel.cursorPos == 5, "composer click places the caret")
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: MouseMoveEvent, x: 780, y: 580),
                                 aiLayout, aiEditorLayout)
  check(app.aiPanel.selectionStart == 5 and
        app.aiPanel.selectionEnd == app.aiPanel.inputText.len,
        "captured drag extends the composer selection outside the panel")
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: MouseUpEvent, x: 780, y: 580,
    button: LeftButton), aiLayout, aiEditorLayout)
  check(not app.interaction.hasActive, "mouse up ends composer drag capture")

  # Window focus loss cancels composer drag selection cleanly.
  app.aiPanel.render(app.uiFont, aiBounds)
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: ox + 2 * 8,
    y: oy + 2, button: LeftButton, clicks: 1), aiLayout, aiEditorLayout)
  check(app.interaction.hasActive, "second composer drag is captured")
  discard app.dispatchInputEvent(Event(kind: WindowFocusLostEvent),
                                 aiLayout, aiEditorLayout)
  check(not app.interaction.hasActive and not app.aiPanel.isSelectingWithMouse(),
        "focus loss cancels composer drag selection")

  # Right-click inside the composer opens cut/copy/paste/select-all menu.
  app.aiPanel.selectionStart = 0
  app.aiPanel.selectionEnd = 5
  app.aiPanel.cursorPos = 5
  app.contextMenu.hide()
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: ox + 2 * 8,
    y: oy + 2, button: RightButton, clicks: 1), aiLayout, aiEditorLayout)
  check(app.contextMenu.isVisible, "right-click in composer opens context menu")
  var itemIds: seq[string] = @[]
  var pasteAction: proc() = nil
  for item in app.contextMenu.items:
    if item.menuType != mitSeparator:
      itemIds.add(item.id)
      if item.id == "paste": pasteAction = item.action
  check("cut" in itemIds and "copy" in itemIds and "paste" in itemIds and
        "selectAll" in itemIds,
        "composer context menu offers cut/copy/paste/select all")
  check(app.aiPanel.selectionStart == 0 and app.aiPanel.selectionEnd == 5,
        "right-click inside composer selection keeps it")
  putClipboardText("HI")
  check(pasteAction != nil, "paste menu action exists")
  if pasteAction != nil: pasteAction()
  check(app.aiPanel.inputText == "HI world\nsecond line",
        "composer context-menu paste replaces the selection")
  app.contextMenu.hide()

  # Right-click in the message area still opens the message context menu.
  app.aiPanel.messages = @[ChatMessage(role: "assistant", content: "answer")]
  app.aiPanel.invalidateBubbleCache()
  app.aiPanel.scrollOffset = 0
  app.aiPanel.render(app.uiFont, aiBounds)
  app.contextMenu.hide()
  app.rootNode = buildNodeTree(app, aiLayout)
  discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: aiBounds.x + 20,
    y: aiBounds.y + 32 + 10, button: RightButton, clicks: 1),
    aiLayout, aiEditorLayout)
  check(app.contextMenu.isVisible, "right-click in message area opens message menu")
  var msgIds: seq[string] = @[]
  for item in app.contextMenu.items:
    if item.menuType != mitSeparator: msgIds.add(item.id)
  check("copy" in msgIds and "copyLast" in msgIds and "clear" in msgIds,
        "message context menu items present")
  check((app.aiPanel.inputFieldBounds(aiBounds)).y < aiBounds.y + aiBounds.h,
        "message context menu boundary uses dynamic composer height")
  app.contextMenu.hide()
  app.aiPanelVisible = false

# --- AI chat context chips, New Chat and agent switching (#57/#60) ----------
block:
  app.uiFont = app.font
  if app.contextMenu == nil:
    app.contextMenu = newContextMenu(app.uiFont)
  app.aiPanelVisible = true
  app.config.aiAgent = "builtin"
  app.aiPanel.showModelControls = true
  app.aiPanel.showVariants = true
  app.aiPanel.clearChat()
  app.aiPanel.clearContextDismissals()
  let cl = computeLayout(app.width, app.height, app.sidebarVisible,
                         app.showTerminal, app.terminalHeight,
                         app.sidebarWidth, app.aiPanelVisible, app.aiPanelWidth)
  let cel = app.editorLayoutFor(cl.editor)
  let panelBounds = cl.rightPanel

  # Context chips mirror file/cursor/selection and the prompt honors removals.
  app.currentBuffer = idx
  app.buffers[idx].ed.setText("alpha beta\nsecond line")
  discard app.buffers[idx].ed.handleInput(Event(kind: KeyDownEvent, key: KeyA,
    mods: {CtrlPressed}), rect(0, 0, 400, 200), true)
  check(app.buffers[idx].ed.hasSelection(),
        "editor select-all prepared context selection")
  app.refreshAiContextChips()
  var kinds: seq[string] = @[]
  for chip in app.aiPanel.contextChips:
    kinds.add(chip.kind)
  check(kinds == @["file", "cursor", "selection"],
        "context chips mirror editor file, cursor and selection context")
  let fullPrompt = app.buildAiPrompt("What?")
  check(fullPrompt.contains("Current file: test.nim") and
        fullPrompt.contains("Cursor at line") and
        fullPrompt.contains("Selected text:"),
        "prompt includes active context chips")
  app.aiPanel.dismissContextChip(2)
  app.refreshAiContextChips()
  let reducedPrompt = app.buildAiPrompt("What?")
  check(not reducedPrompt.contains("Selected text:") and
        reducedPrompt.contains("Current file: test.nim"),
        "dismissed selection chip is excluded from the prompt")
  check(reducedPrompt.endsWith("\n\nWhat?"), "user text stays after context")
  app.aiPanel.clearContextDismissals()
  app.refreshAiContextChips()
  check(app.aiPanel.contextChips.len == 3, "clearing dismissals restores chips")

  # Header New Chat clears the chat; clicking the agent button opens a checked menu.
  app.aiPanel.messages = @[ChatMessage(role: "assistant", content: "hello")]
  app.aiPanel.invalidateBubbleCache()
  app.aiPanel.render(app.uiFont, panelBounds)
  app.rootNode = buildNodeTree(app, cl)
  discard app.dispatchInputEvent(Event(kind: MouseDownEvent,
    x: app.aiPanel.newChatBtnRect.x + 4, y: app.aiPanel.newChatBtnRect.y + 4,
    button: LeftButton, clicks: 1), cl, cel)
  check(app.aiPanel.messages.len == 0, "New Chat button clears the conversation")

  app.aiPanel.messages = @[ChatMessage(role: "assistant", content: "keep")]
  app.aiPanel.invalidateBubbleCache()
  app.aiPanel.render(app.uiFont, panelBounds)
  app.contextMenu.hide()
  app.rootNode = buildNodeTree(app, cl)
  discard app.dispatchInputEvent(Event(kind: MouseDownEvent,
    x: app.aiPanel.agentBtnRect.x + 4, y: app.aiPanel.agentBtnRect.y + 4,
    button: LeftButton, clicks: 1), cl, cel)
  check(app.contextMenu.isVisible, "agent menu button opens context menu")
  var builtinItem: MenuItem = nil
  var newChatItem: MenuItem = nil
  for item in app.contextMenu.items:
    if item.id == "builtin": builtinItem = item
    if item.id == "newchat": newChatItem = item
  check(builtinItem != nil and builtinItem.menuType == mitCheckbox and
        builtinItem.isChecked, "active agent is checked in the agent menu")
  check(newChatItem != nil, "agent menu offers New Chat")
  if builtinItem != nil and builtinItem.action != nil:
    builtinItem.action()
  check(app.aiPanel.messages.len == 1,
        "re-selecting the active agent does not clear the conversation")
  app.contextMenu.hide()

  # Responsive overflow menu exposes Plan/Build and reasoning controls.
  app.aiPanel.planMode = false
  app.aiPanel.reasoningEffort = "high"
  app.aiPanel.render(app.uiFont, panelBounds)
  let tool = app.aiPanel.toolbarLayout(panelBounds)
  check(tool.showModel and tool.showMore,
        "default-width toolbar folds secondary controls into overflow")
  app.contextMenu.hide()
  app.rootNode = buildNodeTree(app, cl)
  discard app.dispatchInputEvent(Event(kind: MouseDownEvent,
    x: tool.moreBtn.x + 4, y: tool.moreBtn.y + 4, button: LeftButton, clicks: 1),
    cl, cel)
  check(app.contextMenu.isVisible, "overflow button opens the more menu")
  var toggleItem: MenuItem = nil
  var effortChecked = false
  for item in app.contextMenu.items:
    if item.id == "togglePlanMode": toggleItem = item
    if item.menuType == mitCheckbox and item.id == "high" and item.isChecked:
      effortChecked = true
  check(toggleItem != nil, "overflow menu has a Plan/Build toggle")
  check(effortChecked, "overflow menu checks the active reasoning effort")
  if toggleItem != nil and toggleItem.action != nil:
    toggleItem.action()
  check(app.aiPanel.planMode, "overflow Plan/Build toggle updates plan mode")
  app.contextMenu.hide()
  app.aiPanelVisible = false

block problemsContextMenu:
  app.contextMenu = newContextMenu(app.uiFont)
  app.showTerminal = true
  app.terminalHeight = 200
  app.bottomPanelTab = "problems"
  app.focus = afEditor
  let diagUri = "file:///tmp/diag_problem.nim"
  app.diagPanel.update(diagUri, @[
    DiagnosticEntry(uri: diagUri, severity: SeverityError, message: "boom",
      source: "nim", line: 4, col: 2),
    DiagnosticEntry(uri: diagUri, severity: SeverityWarning, message: "careful",
      source: "nim", line: 8, col: 0)
  ])
  var navCount = 0
  app.diagPanel.onNavigate = proc(uri: string; line, col: int) = inc navCount
  let pLayout = computeLayout(app.width, app.height, app.sidebarVisible,
                              app.showTerminal, app.terminalHeight,
                              app.sidebarWidth, app.aiPanelVisible,
                              app.aiPanelWidth)
  let pEditorLayout = app.editorLayoutFor(pLayout.editor)
  let pBounds = terminalContentBounds(pLayout)
  let entryY = pBounds.y + DpGroupHeight + DpEntryHeight div 2
  let clickX = pBounds.x + 40

  app.rootNode = buildNodeTree(app, pLayout)
  discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: clickX, y: entryY,
    button: RightButton, clicks: 1), pLayout, pEditorLayout)
  check(app.contextMenu.isVisible, "right-click on problem opens context menu")
  check(navCount == 0, "right-click on problem does not navigate")

  var menuActions: Table[string, MenuItem] = initTable[string, MenuItem]()
  for item in app.contextMenu.items:
    if item.menuType == mitNormal:
      menuActions[item.id] = item
      check(item.isEnabled, "problem menu item enabled: " & item.id)
  for id in ["copySelectedMessage", "copyAllMessages",
             "sendSelectedMessageToAgent", "sendAllMessagesToAgent"]:
    check(id in menuActions, "problem menu contains " & id)

  menuActions["copySelectedMessage"].action()
  check(getClipboardText() == "boom", "copy selected copies clicked problem message")
  menuActions["copyAllMessages"].action()
  check(getClipboardText() == "boom\ncareful", "copy all copies every problem message")

  var sentPrompts: seq[string] = @[]
  app.aiPanel.onSend = proc(text: string) = sentPrompts.add(text)
  menuActions["sendSelectedMessageToAgent"].action()
  check(sentPrompts.len == 1 and "boom" in sentPrompts[0] and
        "diag_problem.nim:5:3" in sentPrompts[0],
        "send selected sends the clicked diagnostic to the agent")
  check(app.aiPanelVisible and app.focus == afAiPanel,
        "send to agent reveals and focuses the AI panel")

  menuActions["sendAllMessagesToAgent"].action()
  check(sentPrompts.len == 2 and "boom" in sentPrompts[1] and
        "careful" in sentPrompts[1],
        "send all sends every diagnostic to the agent")

  app.contextMenu.hide()
  app.rootNode = buildNodeTree(app, pLayout)
  discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: clickX, y: entryY,
    button: LeftButton, clicks: 1), pLayout, pEditorLayout)
  check(navCount == 1, "left-click on problem navigates to it")

  app.diagPanel.update("file:///tmp/diag_hint.nim", @[
    DiagnosticEntry(uri: "file:///tmp/diag_hint.nim", severity: SeverityHint,
      message: "hint msg", source: "nim", line: 1, col: 0),
    DiagnosticEntry(uri: "file:///tmp/diag_hint.nim", severity: SeverityInfo,
      message: "info msg", source: "nim", line: 2, col: 0)
  ])
  app.updateStatus()
  let ls = app.statusBar.leftSections
  check(ls.len >= 4 and ls[ls.len - 4 ..< ls.len] == @["1", "1", "1", "1"],
        "status bar shows error, warning, info, and hint counts")
  check(app.diagSectionBounds(layout.status).w > 0,
        "diagnostic status bar section bounds cover the four counters")

  app.showTerminal = false
  app.bottomPanelTab = "terminal"
  app.diagPanel.store = DiagnosticStore()

block windowResizeMetrics:
  let baseW = app.width
  let baseH = app.height
  check(not app.dispatchInputEvent(Event(kind: WindowMetricsEvent,
    x: baseW + 140, y: baseH + 90), layout, editorLayout),
    "WindowMetricsEvent does not quit the app")
  check(app.width == baseW + 140 and app.height == baseH + 90,
        "WindowMetricsEvent updates app width and height")
  check(app.interaction.consumed, "WindowMetricsEvent is marked consumed")

  discard app.dispatchInputEvent(Event(kind: WindowMetricsEvent,
    x: 0, y: 0), layout, editorLayout)
  check(app.width == baseW + 140 and app.height == baseH + 90,
        "zero-sized minimize metrics do not clobber window dimensions")

  discard app.dispatchInputEvent(Event(kind: WindowResizeEvent,
    x: baseW + 50, y: baseH + 30), layout, editorLayout)
  check(app.width == baseW + 50 and app.height == baseH + 30,
        "legacy WindowResizeEvent still updates dimensions")

block clearConversationConfirmation:
  app.uiFont = app.font
  if app.contextMenu == nil:
    app.contextMenu = newContextMenu(app.uiFont)
  if app.dialogManager == nil:
    app.dialogManager = newDialogManager()
  app.dialogManager.hideAll()
  app.aiPanelVisible = true
  let cl = computeLayout(app.width, app.height, app.sidebarVisible,
                         app.showTerminal, app.terminalHeight,
                         app.sidebarWidth, app.aiPanelVisible,
                         app.aiPanelWidth)
  let el = app.editorLayoutFor(cl.editor)
  let aiBounds = cl.rightPanel
  let prevOnNewSession = app.aiPanel.onNewSession
  var newSessionCalls = 0
  app.aiPanel.onNewSession = proc() = inc newSessionCalls

  proc openClearAction() =
    app.aiPanel.messages = @[ChatMessage(role: "user", content: "keep me")]
    app.aiPanel.invalidateBubbleCache()
    app.aiPanel.scrollOffset = 0
    app.aiPanel.render(app.uiFont, aiBounds)
    app.contextMenu.hide()
    app.rootNode = buildNodeTree(app, cl)
    discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: aiBounds.x + 20,
      y: aiBounds.y + 32 + 10, button: RightButton, clicks: 1), cl, el)
    app.contextMenu.hide()
    var clearAction: proc() = nil
    for item in app.contextMenu.items:
      if item.id == "clear": clearAction = item.action
    check(clearAction != nil, "clear conversation menu action exists")
    clearAction()
    app.contextMenu.hide()

  # 1) Escape cancels without clearing.
  openClearAction()
  check(app.dialogManager.isModalActive(),
        "clear conversation opens a confirmation dialog")
  check(app.aiPanel.messages.len == 1 and newSessionCalls == 0,
        "opening confirmation does not clear messages yet")
  check(app.dialogManager.handleInput(Event(kind: KeyDownEvent, key: KeyEsc)),
        "escape handled by confirmation dialog")
  check(not app.dialogManager.isModalActive() and
        app.aiPanel.messages.len == 1 and newSessionCalls == 0,
        "escape cancels clear without losing messages")

  # 2) Enter triggers the default button, which is Cancel (safe for destructive).
  openClearAction()
  discard app.dialogManager.handleInput(Event(kind: KeyDownEvent, key: KeyEnter))
  check(not app.dialogManager.isModalActive() and
        app.aiPanel.messages.len == 1 and newSessionCalls == 0,
        "enter defaults to cancel and keeps conversation")

  # 3) Clicking the affirmative button clears and notifies onNewSession once.
  openClearAction()
  let topDlg = app.dialogManager.dialogs[^1]
  var yesIdx = -1
  for i, btn in topDlg.buttons:
    if btn.result == drYes: yesIdx = i
  check(yesIdx >= 0, "confirmation dialog has affirmative button")
  const (bw, bh, bs) = (80, 30, 10)
  let totalW = topDlg.buttons.len * (bw + bs) - bs
  let bx = topDlg.bounds.x + (topDlg.bounds.w - totalW) div 2 + yesIdx * (bw + bs) + 5
  let by = topDlg.bounds.y + topDlg.bounds.h - bh - 20 + 5
  discard app.dialogManager.handleInput(Event(kind: MouseDownEvent, x: bx, y: by,
    button: LeftButton, clicks: 1))
  check(not app.dialogManager.isModalActive() and
        app.aiPanel.messages.len == 0 and newSessionCalls == 1,
        "confirming clear empties messages and fires onNewSession once")

  app.aiPanel.onNewSession = prevOnNewSession
  app.aiPanel.clearChat()
  app.aiPanelVisible = false
  app.dialogManager.hideAll()

echo "All app interaction tests passed!"
