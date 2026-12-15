include ../src/app/app
import ../src/core/config as config
from pixie import newImage
import pixie/fileformats/svg

proc check(condition: bool; message: string) =
  if not condition:
    echo "FAIL: ", message
    quit(1)

var app = createApp(config.defaultConfig())
initCommands(app)
for commandId in ["editor.splitRight", "editor.splitDown", "editor.focusNextPane",
                  "editor.focusPreviousPane", "editor.moveTabNextPane", "editor.closePane"]:
  check(app.commands.hasCommand(commandId), commandId & " is registered")
check(app.commands.keybindings[({CtrlPressed}, KeyF2)] == "editor.splitRight",
      "split right has a configurable default binding")
check(app.commands.keybindings[({CtrlPressed, ShiftPressed}, KeyF2)] == "editor.splitDown",
      "split down has a configurable default binding")

app.font = Font(1)
app.screen = asWorkspace
app.statusBar = newStatusBar()
app.gitPanel = newGitPanel()
app.diagPanel = newDiagnosticsPanel()
app.searchPanel = newSearchPanel(Font(0), FontMetrics(), app.config)
var sourceEditor = createSynEdit(app.font)
sourceEditor.setText("one\ntwo\nthree")
let sourceIdx = app.addAppBuffer(Buffer(documentId: -1, ed: sourceEditor, path: "shared.nim"))
let sourceId = app.buffers[sourceIdx].id

app.currentBuffer = sourceIdx
app.commands.exec("editor.splitRight")
check(app.activePaneId == 1, "split focuses the new pane")
let cloneIdx = app.currentBuffer
check(cloneIdx > sourceIdx, "clone gets a distinct buffer")
check(app.buffers[cloneIdx].id != sourceId, "clone gets a stable distinct ID")
check(app.buffers[cloneIdx].documentId == app.buffers[sourceIdx].documentId,
      "clone shares the document ID")

app.buffers[cloneIdx].ed.gotoLine(2, 1)
app.buffers[cloneIdx].ed.firstLine = 1
app.buffers[cloneIdx].ed.firstLineOffset = 4
check(app.buffers[cloneIdx].ed.currentLine == 1, "clone initial line")
app.buffers[sourceIdx].ed.gotoPos(0)
app.buffers[sourceIdx].ed.insertText("zero\n")
app.syncDocumentViews()

check(app.buffers[cloneIdx].ed.fullText() == "zero\none\ntwo\nthree",
      "source edit propagates to clone")
check(app.buffers[cloneIdx].ed.currentLine == 1, "clone cursor line is preserved")
check(app.buffers[cloneIdx].ed.currentCol == 1, "clone cursor column is preserved")
check(app.buffers[cloneIdx].ed.firstLine == 1, "clone scroll position is preserved")
check(app.buffers[cloneIdx].ed.changed, "propagated edit marks clone dirty")

app.currentBuffer = cloneIdx
app.buffers[cloneIdx].ed.insertText("!")
app.syncDocumentViews()
check(app.buffers[sourceIdx].ed.fullText() == app.buffers[cloneIdx].ed.fullText(),
      "clone edit propagates back to source")

app.syncDocumentViews()
check(app.buffers[sourceIdx].ed.fullText() == app.buffers[cloneIdx].ed.fullText(),
      "repeated synchronization is stable")

let cloneId = app.buffers[cloneIdx].id
app.commands.exec("editor.moveTabNextPane")
check(app.activePaneId == 0, "moving tab focuses the destination pane")
check(app.paneIdForBuffer(cloneId) == 0, "move operation changes tab ownership")
app.commands.exec("editor.moveTabNextPane")
check(app.paneIdForBuffer(cloneId) == 1, "tab can be moved back")

app.commands.exec("editor.splitDown")
check(app.editorTree.paneIds() == @[0, 1, 2], "nested split down adds a third pane")
let thirdIdx = app.currentBuffer
check(app.buffers[thirdIdx].documentId == app.buffers[sourceIdx].documentId,
      "nested split shares the same document")
app.commands.exec("editor.closePane")
check(app.editorTree.paneIds() == @[0, 1], "close pane collapses the split")
check(app.bufferIndexById(cloneId) >= 0, "closing one view preserves its sibling view")

app.focusPane(1)
app.closeBuffer(app.currentBuffer)
check(app.editorTree.paneIds() == @[0], "closing the last tab collapses its pane")
check(app.activePaneId == 0, "focus moves to the remaining pane")
check(app.currentBuffer == 0 and app.buffers[0].id == sourceId,
      "remaining pane's buffer becomes active")
check(app.buffers.len == 1, "last sibling buffer retains its stable identity")
app.focusNextEditor()
check(app.currentBuffer == 0 and app.activePaneId == 0, "focus navigation reaches remaining editor")

var longLines: seq[string]
for i in 0 ..< 100:
  longLines.add("line " & $i)
app.buffers[0].ed.setText(longLines.join("\n"))
app.buffers[0].ed.markChanged()
app.syncDocumentViews()
app.commands.exec("editor.splitRight")
let inactivePaneId = 0
let activePaneId = app.activePaneId
let activeBuffer = app.currentBuffer
app.buffers[activeBuffer].ed.firstLine = 0
app.buffers[app.bufferIndexById(app.editorTree.findPaneNode(inactivePaneId).pane.activeBufferId)].ed.firstLine = 0
fontRelays.getFontMetrics = proc(f: Font): FontMetrics =
  FontMetrics(ascent: 8, descent: 2, lineHeight: 10)
app.sidebarVisible = false
let wheelLayout = computeLayout(800, 600, app.sidebarVisible, app.showTerminal,
                                app.terminalHeight, app.sidebarWidth,
                                app.aiPanelVisible, app.aiPanelWidth)
let wheelEditorLayout = app.editorLayoutFor(wheelLayout.editor)
let inactiveBounds = app.paneEditorBounds(wheelEditorLayout, inactivePaneId)
app.mouseX = inactiveBounds.x + 20
app.mouseY = inactiveBounds.y + 20
app.focus = afEditor
app.rootNode = buildNodeTree(app, wheelLayout)
discard app.dispatchInputEvent(Event(kind: MouseWheelEvent, x: 0, y: -1),
                               wheelLayout, wheelEditorLayout)
let scrolledBuffer = app.bufferIndexById(app.editorTree.findPaneNode(inactivePaneId).pane.activeBufferId)
check(app.buffers[scrolledBuffer].ed.firstLine > 0, "wheel scrolls the hovered inactive pane")
check(app.activePaneId == activePaneId, "wheel scrolling does not change pane focus")
check(app.buffers[activeBuffer].ed.firstLine == 0, "wheel does not scroll the non-hovered active pane")

# Closing the last tab of an inactive pane collapses that pane too, without
# stealing focus from the active one.
let activeBufferId = app.buffers[activeBuffer].id
let inactiveIdx = app.bufferIndexById(app.editorTree.findPaneNode(inactivePaneId).pane.activeBufferId)
app.closeBuffer(inactiveIdx)
check(app.editorTree.paneIds() == @[activePaneId], "closing an inactive pane's last tab collapses it")
check(app.activePaneId == activePaneId, "closing an inactive pane keeps the active pane focused")
check(app.currentBuffer >= 0 and app.buffers[app.currentBuffer].id == activeBufferId,
      "active pane's buffer remains current after buffer list shifts")
check(app.buffers.len == 1, "only the closed inactive buffer is removed")

for name in ["split-horizontal.svg", "split-vertical.svg"]:
  let path = currentSourcePath().parentDir().parentDir() / "resources" / "icons" / "codicons" / name
  let image = newImage(parseSvg(readFile(path), 16, 16))
  check(image.width == 16 and image.height == 16, name & " parses at the standard icon size")

echo "split editor synchronization tests passed"
