## App-level tests for pinned tabs, bulk close, tab reordering and persistence.

include ../src/app/app
import ../src/core/config as config
import std/[os, strutils]
import jsony
import uirelays/screen as uiscreen
import uirelays/coords as uicoords

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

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
windowRelays.setWindowTitle = proc(title: string) = discard
windowRelays.setCursor = proc(c: CursorKind) = discard

proc newTestApp(): App =
  var a = createApp(config.defaultConfig())
  a.font = Font(1)
  a.uiFont = Font(1)
  a.screen = asWorkspace
  a.statusBar = newStatusBar()
  a.gitPanel = newGitPanel()
  a.diagPanel = newDiagnosticsPanel()
  a.searchPanel = newSearchPanel(Font(0), FontMetrics(), a.config)
  a.notificationManager = newNotificationManager(rect(0, 0, 800, 600), a.font)
  a.dialogManager = newDialogManager()
  a.contextMenu = newContextMenu(a.font)
  a.tooltip = newTooltip()
  a.commandPalette = newCommandPalette()
  a.themeSelector = newThemeSelector()
  a.comp = initCompletion(a.font)
  a.sidebarVisible = false
  a.showTerminal = false
  a.aiPanelVisible = false
  a.width = 800
  a.height = 600
  result = a

proc addBuffer(app: App; path, text: string; modified = false): int =
  var ed = createSynEdit(app.font)
  ed.setText(text)
  if modified:
    ed.markChanged()
  result = app.addAppBuffer(Buffer(documentId: -1, ed: ed, path: path,
                                   isPinned: path in app.config.pinnedTabs))
  app.currentBuffer = result

proc paneBufferIds(app: App; paneId = 0): seq[int] =
  let node = app.editorTree.findPaneNode(paneId)
  if node != nil:
    result = node.pane.bufferIds

proc tabIds(bar: TabBar): seq[string] =
  for tab in bar.tabs:
    result.add tab.id

proc tabBoundsFor(bar: TabBar; tabId: string): uicoords.Rect =
  let idx = bar.tabIndex(tabId)
  if idx >= 0:
    result = bar.tabs[idx].bounds

# ---- Pinned tabs, ordering, command palette registration, persistence ----
var app = newTestApp()
initCommands(app)
registerPaletteCommands(app)
for id in ["tabs.pin", "tabs.unpin", "tabs.togglePin", "tabs.moveLeft",
           "tabs.moveRight", "file.closeOthers", "file.closeToRight",
           "file.closeSaved", "file.closeAll"]:
  check(app.commands.hasCommand(id), id & " command is registered")
  var found = false
  for cmd in app.commandPalette.commands:
    if cmd.id == id:
      found = true
      break
  check(found, id & " palette entry is registered")
check(app.commands.keybindings[({CtrlPressed, ShiftPressed}, KeyPageUp)] == "tabs.moveLeft",
      "move tab left keybinding")
check(app.commands.keybindings[({CtrlPressed, ShiftPressed}, KeyPageDown)] == "tabs.moveRight",
      "move tab right keybinding")

let aIdx = app.addBuffer("/virtual/a.nim", "alpha\nline2\nline3")
let bIdx = app.addBuffer("/virtual/b.nim", "beta")
let cIdx = app.addBuffer("/virtual/c.nim", "gamma")
app.switchBuffer(aIdx)
let aId = app.buffers[aIdx].id
let bId = app.buffers[bIdx].id
let cId = app.buffers[cIdx].id
let bar0 = app.ensurePaneTabBar(0)
check(tabIds(bar0) == @[$aId, $bId, $cId], "tabs start in buffer order")

# Tab context menu exposes bulk close, pin and reorder actions.
let menuLayout = computeLayout(app.width, app.height, app.sidebarVisible,
                               app.showTerminal, app.terminalHeight,
                               app.sidebarWidth, app.aiPanelVisible,
                               app.aiPanelWidth)
let menuEditorLayout = app.editorLayoutFor(menuLayout.editor)
bar0.setBounds(app.paneTabsBounds(menuEditorLayout, 0))
bar0.updateLayout(app.uiFont)
let aTabBounds = bar0.tabBoundsFor($aId)
check(app.handleContextMenuAt(menuLayout, menuEditorLayout,
  Event(kind: MouseDownEvent, x: aTabBounds.x + 10, y: aTabBounds.y + 10,
        button: RightButton)), "right-click on tab opens context menu")
check(app.contextMenu.isVisible, "tab context menu becomes visible")
var menuIds: seq[string] = @[]
for item in app.contextMenu.items:
  menuIds.add item.id
for id in ["close", "closeOthers", "closeRight", "closeSaved", "closeAll",
           "pin", "moveLeft", "moveRight"]:
  check(id in menuIds, id & " present in tab context menu")
app.contextMenu.hideAll()

check(app.setBufferPinned(bId, true, persist = false), "pin buffer")
check(app.buffers[bIdx].isPinned, "buffer pinned flag set")
check(bar0.isTabPinned($bId), "tab pinned flag set")
check(paneBufferIds(app) == @[bId, aId, cId], "pinned tab moves before unpinned")
check(tabIds(bar0) == @[$bId, $aId, $cId], "tab bar reflects pinned ordering")
check(app.config.pinnedTabs == @["/virtual/b.nim"], "pinned path recorded in config")
check(app.currentBuffer == aIdx, "pinning does not change active buffer")
bar0.updateLayout(app.uiFont)
let bTabBounds = bar0.tabBoundsFor($bId)
check(app.handleContextMenuAt(menuLayout, menuEditorLayout,
  Event(kind: MouseDownEvent, x: bTabBounds.x + 10, y: bTabBounds.y + 10,
        button: RightButton)), "right-click on pinned tab opens context menu")
menuIds = @[]
for item in app.contextMenu.items:
  menuIds.add item.id
check("unpin" in menuIds, "pinned tab context menu offers Unpin")
app.contextMenu.hideAll()

check(app.setBufferPinned(cId, true, persist = false), "pin second buffer")
check(paneBufferIds(app) == @[bId, cId, aId], "multiple pinned tabs stay before unpinned")
check(app.setBufferPinned(bId, false, persist = false), "unpin buffer")
check(paneBufferIds(app) == @[cId, bId, aId], "unpinned tab joins unpinned group")
check(app.config.pinnedTabs == @["/virtual/c.nim"], "config drops unpinned path")

let restored = app.config.toJson().fromJson(config.AppConfig)
check(restored.pinnedTabs == @["/virtual/c.nim"], "pinned tab config survives serialization")

# openBuffer restores pinned state from persisted config paths.
let tempPath = getTempDir() / "drift_tab_persist_test.txt"
writeFile(tempPath, "restored\n")
app.config.pinnedTabs = @[tempPath]
let rIdx = app.openBuffer(tempPath)
check(rIdx >= 0 and app.buffers[rIdx].isPinned, "opened buffer restores pinned state")
let rId = app.buffers[rIdx].id
check(bar0.tabIndex($rId) >= 0 and bar0.tabs[bar0.tabIndex($rId)].isPinned,
      "restored pinned tab is marked pinned")
if fileExists(tempPath): removeFile(tempPath)

# ---- Bulk close: confirmation, pinned protection, saved filtering ----
var bapp = newTestApp()
let pIdx = bapp.addBuffer("/virtual/pinned.nim", "pin")
let xIdx = bapp.addBuffer("/virtual/active.nim", "active")
let dIdx = bapp.addBuffer("/virtual/dirty.nim", "dirty", modified = true)
discard bapp.addBuffer("/virtual/right.nim", "right")
let pId = bapp.buffers[pIdx].id
let xId = bapp.buffers[xIdx].id
check(bapp.setBufferPinned(pId, true, persist = false), "pin tab for bulk close")
bapp.switchBuffer(xIdx)

bapp.closeOtherTabs()
check(bapp.buffers.len == 4, "dirty bulk close waits for confirmation")
check(bapp.dialogManager.dialogs.len == 1 and bapp.dialogManager.dialogs[^1].isVisible,
      "bulk close shows confirmation dialog")
let cancelDlg = bapp.dialogManager.dialogs[^1]
cancelDlg.onResult(drCancel)
cancelDlg.hide()
check(bapp.buffers.len == 4, "cancel leaves all tabs open")
check(bapp.paneBufferIds().len == 4, "cancel leaves pane tabs intact")

bapp.closeOtherTabs()
let dontSaveDlg = bapp.dialogManager.dialogs[^1]
dontSaveDlg.onResult(drDontSave)
dontSaveDlg.hide()
check(bapp.buffers.len == 2, "don't save closes unpinned other tabs")
check(bapp.paneBufferIds() == @[pId, xId], "pinned and active tabs remain after Close Others")
check(bapp.currentBuffer == bapp.bufferIndexById(xId), "Close Others keeps active tab focused")

# Close to the Right skips pinned tabs and left tabs.
var rapp = newTestApp()
let rPinnedIdx = rapp.addBuffer("/virtual/rp.nim", "rp")
discard rapp.setBufferPinned(rPinnedIdx, true, persist = false)
let rAnchorIdx = rapp.addBuffer("/virtual/ra.nim", "ra")
let rRight1Idx = rapp.addBuffer("/virtual/r1.nim", "r1")
let rRight2Idx = rapp.addBuffer("/virtual/r2.nim", "r2")
rapp.switchBuffer(rAnchorIdx)
let rPinnedId = rapp.buffers[rPinnedIdx].id
let rAnchorId = rapp.buffers[rAnchorIdx].id
let rRight1Id = rapp.buffers[rRight1Idx].id
let rRight2Id = rapp.buffers[rRight2Idx].id
rapp.closeTabsToRight()
check(rapp.buffers.len == 2, "Close to the Right closes unpinned tabs right of anchor")
check(rapp.paneBufferIds() == @[rPinnedId, rAnchorId], "pinned and left tabs remain")
check(rapp.bufferIndexById(rRight1Id) < 0 and rapp.bufferIndexById(rRight2Id) < 0,
      "right tabs removed")
check(rapp.currentBuffer == rapp.bufferIndexById(rAnchorId),
      "Close to the Right keeps anchor focused")

# Close Saved closes clean unpinned tabs and preserves modified and pinned tabs.
var sapp = newTestApp()
let sPinnedIdx = sapp.addBuffer("/virtual/sp.nim", "sp")
discard sapp.setBufferPinned(sPinnedIdx, true, persist = false)
let sDirtyIdx = sapp.addBuffer("/virtual/sd.nim", "dirty", modified = true)
let sClean1Idx = sapp.addBuffer("/virtual/sc1.nim", "clean")
let sClean2Idx = sapp.addBuffer("/virtual/sc2.nim", "clean")
sapp.switchBuffer(sDirtyIdx)
let sPinnedId = sapp.buffers[sPinnedIdx].id
let sDirtyId = sapp.buffers[sDirtyIdx].id
let sClean1Id = sapp.buffers[sClean1Idx].id
let sClean2Id = sapp.buffers[sClean2Idx].id
sapp.closeSavedTabs()
check(sapp.buffers.len == 2, "Close Saved closes only clean unpinned tabs")
check(sapp.paneBufferIds() == @[sPinnedId, sDirtyId], "pinned and dirty tabs remain")
check(sapp.bufferIndexById(sClean1Id) < 0 and sapp.bufferIndexById(sClean2Id) < 0,
      "clean tabs gone")
check(sapp.currentBuffer == sapp.bufferIndexById(sDirtyId),
      "Close Saved keeps modified active tab focused")

# Close All confirms unsaved changes and leaves pinned tabs open.
var aapp = newTestApp()
let aPinnedIdx = aapp.addBuffer("/virtual/ap.nim", "ap")
discard aapp.setBufferPinned(aPinnedIdx, true, persist = false)
let aDirtyIdx = aapp.addBuffer("/virtual/ad.nim", "dirty", modified = true)
discard aapp.addBuffer("/virtual/ac.nim", "clean")
aapp.switchBuffer(aDirtyIdx)
let aPinnedId = aapp.buffers[aPinnedIdx].id
let aDirtyId = aapp.buffers[aDirtyIdx].id
aapp.closeAllTabs()
check(aapp.buffers.len == 3, "Close All with dirty tab waits for confirmation")
let allDlg = aapp.dialogManager.dialogs[^1]
allDlg.onResult(drDontSave)
allDlg.hide()
check(aapp.buffers.len == 1, "Close All removes unpinned tabs")
check(aapp.paneBufferIds() == @[aPinnedId], "Close All preserves pinned tabs")
check(aapp.currentBuffer == aapp.bufferIndexById(aPinnedId),
      "focus moves to remaining pinned tab")
check(aapp.bufferIndexById(aDirtyId) < 0, "dirty tab closed after don't save")

# Save confirmation writes dirty files before closing.
var fapp = newTestApp()
let savePath = getTempDir() / "drift_tab_save_test.nim"
writeFile(savePath, "original\n")
let fIdx = fapp.addBuffer(savePath, "changed\n", modified = true)
discard fIdx
fapp.closeAllTabs()
check(fapp.buffers.len == 1 and fapp.dialogManager.dialogs.len == 1,
      "Save All shows confirmation for dirty file")
let saveDlg = fapp.dialogManager.dialogs[^1]
saveDlg.onResult(drSave)
saveDlg.hide()
check(fapp.buffers.len == 0, "saved dirty tab closes")
check(readFile(savePath) == "changed\n", "save confirmation writes file before closing")
if fileExists(savePath): removeFile(savePath)

# ---- Drag-and-drop reordering, keyboard movement, cross-pane move ----
var dapp = newTestApp()
initCommands(dapp)
let maIdx = dapp.addBuffer("/virtual/ma.nim", "line0\nline1\nline2\nline3")
let mbIdx = dapp.addBuffer("/virtual/mb.nim", "b0\nb1\nb2")
let mcIdx = dapp.addBuffer("/virtual/mc.nim", "c")
dapp.switchBuffer(maIdx)
let maId = dapp.buffers[maIdx].id
let mbId = dapp.buffers[mbIdx].id
let mcId = dapp.buffers[mcIdx].id
# Edit the dragged buffer and give it a scroll position to ensure both survive.
dapp.buffers[maIdx].ed.gotoPos(0)
dapp.buffers[maIdx].ed.insertText("edited\n")
dapp.buffers[maIdx].ed.firstLine = 1
dapp.buffers[maIdx].ed.firstLineOffset = 7

let layout = computeLayout(dapp.width, dapp.height, dapp.sidebarVisible,
                           dapp.showTerminal, dapp.terminalHeight,
                           dapp.sidebarWidth, dapp.aiPanelVisible,
                           dapp.aiPanelWidth)
let editorLayout = dapp.editorLayoutFor(layout.editor)
let bar = dapp.ensurePaneTabBar(0)
bar.setBounds(dapp.paneTabsBounds(editorLayout, 0))
bar.updateLayout(dapp.uiFont)
let aBounds = bar.tabBoundsFor($maId)
let cBounds = bar.tabBoundsFor($mcId)
check(aBounds.w > 0 and cBounds.w > 0, "tab bounds computed")
dapp.rootNode = buildNodeTree(dapp, layout)
discard dapp.dispatchInputEvent(Event(kind: MouseDownEvent,
  x: aBounds.x + 20, y: aBounds.y + 10, button: LeftButton, clicks: 1),
  layout, editorLayout)
check(dapp.interaction.hasActive and
      dapp.interaction.active.kind == ikTabDrag and
      dapp.interaction.active.tabId == $maId,
      "mouse down on tab starts captured drag")
let dropX = cBounds.x + cBounds.w - 2
discard dapp.dispatchInputEvent(Event(kind: MouseMoveEvent,
  x: dropX, y: cBounds.y + 10), layout, editorLayout)
check(bar.draggingTabId == $maId, "moving pointer starts drag state")
check(bar.dropIndex == 3, "drag computes insertion indicator index")
check(bar.tabsDirty, "drag marks tab bar dirty for indicator rendering")
discard dapp.dispatchInputEvent(Event(kind: MouseUpEvent,
  x: dropX, y: cBounds.y + 10, button: LeftButton), layout, editorLayout)
check(not dapp.interaction.hasActive, "mouse up ends tab drag interaction")
check(bar.draggingTabId.len == 0 and bar.dropIndex == -1, "drop clears drag indicator")
check(tabIds(bar) == @[$mbId, $mcId, $maId], "drop reorders tabs in bar")
check(paneBufferIds(dapp) == @[mbId, mcId, maId], "drop mirrors order into pane state")
check(dapp.currentBuffer == dapp.bufferIndexById(maId),
      "active buffer stays focused after reorder")
check(dapp.buffers[dapp.bufferIndexById(maId)].ed.fullText ==
      "edited\nline0\nline1\nline2\nline3", "buffer edits survive reorder")
check(dapp.buffers[dapp.bufferIndexById(maId)].ed.firstLine == 1,
      "scroll position survives reorder")

# Keyboard alternatives move the active tab left and right.
check(dapp.commands.dispatch(Event(kind: KeyDownEvent, key: KeyPageUp,
  mods: {CtrlPressed, ShiftPressed})), "move tab left shortcut dispatches")
check(tabIds(bar) == @[$mbId, $maId, $mcId], "keyboard move left reorders tabs")
check(paneBufferIds(dapp) == @[mbId, maId, mcId], "keyboard move left updates pane")
check(dapp.commands.dispatch(Event(kind: KeyDownEvent, key: KeyPageDown,
  mods: {CtrlPressed, ShiftPressed})), "move tab right shortcut dispatches")
check(tabIds(bar) == @[$mbId, $mcId, $maId], "keyboard move right reorders tabs")

# Moving a tab to another split pane preserves its edits and scroll position.
dapp.splitActiveEditor(soHorizontal)
check(dapp.editorTree.paneIds() == @[0, 1], "split creates destination pane")
dapp.focusPane(0)
dapp.switchBuffer(dapp.bufferIndexById(mbId))
dapp.buffers[dapp.bufferIndexById(mbId)].ed.firstLine = 1
let mbTextBefore = dapp.buffers[dapp.bufferIndexById(mbId)].ed.fullText
let mbLineBefore = dapp.buffers[dapp.bufferIndexById(mbId)].ed.firstLine
dapp.ensurePaneTabBar(0).updateLayout(dapp.uiFont)
check(dapp.finishTabDrag(0, $mbId, 1, 0), "drag between panes moves tab")
check(dapp.paneIdForBuffer(mbId) == 1, "moved tab belongs to destination pane")
check(mbId notin paneBufferIds(dapp, 0), "source pane loses moved tab")
let p1 = dapp.editorTree.findPaneNode(1)
check(p1 != nil and mbId in p1.pane.bufferIds, "destination pane gains moved tab")
check(p1.pane.bufferIds[0] == mbId, "cross-pane drop respects insertion index")
check(p1.pane.activeBufferId == mbId, "moved tab becomes active in destination")
check(dapp.activePaneId == 1, "destination pane receives focus")
let mbAfter = dapp.buffers[dapp.bufferIndexById(mbId)]
check(mbAfter.ed.fullText == mbTextBefore, "edits survive cross-pane move")
check(mbAfter.ed.firstLine == mbLineBefore, "scroll position survives cross-pane move")

echo "tab app tests passed"
