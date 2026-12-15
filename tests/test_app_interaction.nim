## App-level interaction tests: capture lifecycle, cancel on focus loss/Escape,
## centralized hit testing and cursor resolution.
include ../src/app/app
import ../src/core/config as config
import uirelays/screen as uiscreen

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

echo "All app interaction tests passed!"
