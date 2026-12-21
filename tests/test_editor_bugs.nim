## Regression tests for editor correctness bugs:
## auto-close undo/selection, selection/navigation keys, config toggles,
## dirty close confirmation, EOL/Tab preservation and shortcut bindings.
import std/[os, times]
include ../src/app/app
import ../src/core/config as config

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var app = createApp(config.defaultConfig())
initCommands(app)
app.font = Font(1)
app.uiFont = Font(1)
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
app.focus = afEditor

let layout = computeLayout(app.width, app.height, app.sidebarVisible,
                           app.showTerminal, app.terminalHeight,
                           app.sidebarWidth, app.aiPanelVisible,
                           app.aiPanelWidth)
let editorLayout = app.editorLayoutFor(layout.editor)

proc textEvent(s: string): Event =
  result = Event(kind: TextInputEvent)
  for i, c in s:
    if i < 4: result.text[i] = c

proc keyEvent(key: KeyCode; mods: set[Modifier] = {}): Event =
  Event(kind: KeyDownEvent, key: key, mods: mods)

proc newEditor(text: string): int =
  var ed = createSynEdit(app.font)
  ed.setText(text)
  ed.smartIndent = app.config.autoIndent
  result = app.addAppBuffer(Buffer(documentId: -1, ed: ed, path: ""))
  app.currentBuffer = result
  app.focus = afEditor

# --- auto-close: pair backspace must keep undo stack and dirty flag ---------
block:
  let idx = newEditor("")
  discard app.handleEditorInput(0, textEvent("a"), editorLayout, true)
  discard app.handleEditorInput(0, textEvent("("), editorLayout, true)
  check(app.buffers[idx].ed.fullText() == "a()", "auto-close inserts pair")
  check(app.buffers[idx].ed.cursor == 2, "caret lands inside pair")
  discard app.handleEditorInput(0, keyEvent(KeyBackspace), editorLayout, true)
  check(app.buffers[idx].ed.fullText() == "a", "backspace deletes empty pair")
  check(app.buffers[idx].ed.changed, "pair delete keeps dirty flag")
  app.buffers[idx].ed.undo()
  check(app.buffers[idx].ed.fullText() == "a()", "pair delete is undoable")
  app.buffers[idx].ed.undo()
  check(app.buffers[idx].ed.fullText() == "a", "earlier edit still in undo stack")
  app.buffers[idx].ed.redo()
  check(app.buffers[idx].ed.fullText() == "a()", "redo still works after pair delete")

# --- auto-close: typing opener with a selection wraps it --------------------
block:
  let idx = newEditor("hello")
  discard app.handleEditorInput(0, keyEvent(KeyA, {CtrlPressed}), editorLayout, true)
  check(app.buffers[idx].ed.hasSelection(), "Ctrl+A selects all")
  discard app.handleEditorInput(0, textEvent("("), editorLayout, true)
  check(app.buffers[idx].ed.fullText() == "(hello)",
        "opener wraps selection instead of replacing it, got: " &
        app.buffers[idx].ed.fullText())

# --- selection and navigation keys -----------------------------------------
block:
  var text = ""
  for i in 0 ..< 80: text.add("line " & $i & "\n")
  let idx = newEditor(text)
  let ed = addr app.buffers[idx].ed
  ed[].span = 10
  ed[].gotoLine(20, 0)
  let beforeLine = ed[].currentLine
  discard ed[].handleInput(keyEvent(KeyPageDown, {ShiftPressed}),
                           rect(0, 0, 400, 200), true)
  check(ed[].hasSelection(), "Shift+PageDown keeps a selection")
  check(ed[].currentLine > beforeLine, "Shift+PageDown moves down")
  let selLen = ed[].getSelectedText().len
  check(selLen > 0, "Shift+PageDown selects lines")

  ed[].gotoLine(2, 0)
  discard ed[].handleInput(keyEvent(KeyEnd, {CtrlPressed}),
                           rect(0, 0, 400, 200), true)
  check(ed[].cursor == ed[].len, "Ctrl+End moves to end of document")
  discard ed[].handleInput(keyEvent(KeyHome, {CtrlPressed, ShiftPressed}),
                           rect(0, 0, 400, 200), true)
  check(ed[].hasSelection() and ed[].getSelectedText() == text,
        "Ctrl+Shift+Home selects to document start")
  discard ed[].handleInput(keyEvent(KeyHome, {CtrlPressed}),
                           rect(0, 0, 400, 200), true)
  check(ed[].cursor == 0 and not ed[].hasSelection(),
        "Ctrl+Home moves to start of document")

# --- smartIndent follows config --------------------------------------------
block:
  app.config.autoIndent = false
  let tmpDir = getTempDir() / "drift_bug_test_" & $getTime().toUnix()
  createDir(tmpDir)
  let path = tmpDir / "indent.txt"
  writeFile(path, "  x")
  let idx = app.openBuffer(path)
  check(idx >= 0, "openBuffer succeeds")
  check(not app.buffers[idx].ed.smartIndent, "new buffer receives autoIndent=false")
  app.buffers[idx].ed.gotoPos(3)
  discard app.handleEditorInput(app.activePaneId, keyEvent(KeyEnter),
                                editorLayout, true)
  check(app.buffers[idx].ed.fullText() == "  x\n",
        "autoIndent=false inserts a bare newline")
  app.buffers[idx].ed.undo()
  app.buffers[idx].ed.smartIndent = true
  app.buffers[idx].ed.gotoPos(3)
  discard app.handleEditorInput(app.activePaneId, keyEvent(KeyEnter),
                                editorLayout, true)
  check(app.buffers[idx].ed.fullText() == "  x\n  ",
        "smartIndent=true copies line indentation")
  app.config.autoIndent = true
  removeDir(tmpDir)

# --- bracket highlight toggle clears markers --------------------------------
block:
  let idx = newEditor("(abc)")
  app.buffers[idx].ed.gotoPos(0)
  app.config.bracketHighlight = true
  app.updateBracketMatchMarkers()
  check(app.bufferMarkers[idx].sources[msBracketMatch].len == 2,
        "bracket match markers exist when enabled")
  app.config.bracketHighlight = false
  app.updateBracketMatchMarkers()
  check(app.bufferMarkers[idx].sources[msBracketMatch].len == 0,
        "bracket match markers cleared when disabled")
  app.config.bracketHighlight = true

# --- closing a dirty buffer prompts first ----------------------------------
block:
  let idx = newEditor("dirty text")
  app.buffers[idx].ed.markChanged()
  let id = app.buffers[idx].id
  app.commands.exec("file.close")
  check(app.dialogManager != nil and app.dialogManager.dialogs.len > 0,
        "closing a dirty buffer opens confirmation")
  check(app.bufferIndexById(id) >= 0, "dirty buffer stays open while confirming")
  discard app.dialogManager.handleInput(Event(kind: KeyDownEvent, key: KeyEsc))
  check(app.bufferIndexById(id) >= 0, "cancel keeps the dirty buffer")
  check(not app.dialogManager.isModalActive(), "cancel dismisses the dialog")
  app.requestCloseBuffer(app.bufferIndexById(id))
  check(app.dialogManager.dialogs.len > 0, "second close prompts again")
  let dlg = app.dialogManager.dialogs[^1]
  dlg.onResult(drDontSave)
  check(app.bufferIndexById(id) < 0, "discard closes the dirty buffer")

# --- EOL and Tab preservation ----------------------------------------------
block:
  let tmpDir = getTempDir() / "drift_eol_test_" & $getTime().toUnix()
  createDir(tmpDir)
  let path = tmpDir / "eol.txt"
  const original = "\talpha\r\n\tbeta\r\n"
  writeFile(path, original)
  var ed = createSynEdit(app.font)
  ed.loadFromFile(path)
  check(ed.fullText == "\talpha\n\tbeta\n", "buffer keeps tabs and normalizes EOL")
  check(ed.eol == "\r\n" and ed.eolName == "CRLF", "CRLF detected on load")
  ed.saveToFile(path)
  check(readFile(path) == original, "save preserves CRLF and tabs byte-for-byte")

  ed.gotoPos(0)
  ed.insertText("x")
  ed.saveToFile(path)
  check(readFile(path) == "x\talpha\r\n\tbeta\r\n",
        "edits keep CRLF and tabs on save")

  ed.setText("a\rb\r")
  check(ed.fullText == "a\nb\n" and ed.eol == "\r",
        "lone CR is treated as line break and remembered")
  ed.saveToFile(path)
  check(readFile(path) == "a\rb\r", "CR EOL saved back as CR")

  ed.setText("")
  ed.insertText("a\r\nb\tc\rd")
  check(ed.fullText == "a\nb\tc\nd", "paste normalizes line endings and keeps tabs")
  removeDir(tmpDir)

# --- encoding detection and round-trip --------------------------------------
block:
  let tmpDir = getTempDir() / "drift_enc_test_" & $getTime().toUnix()
  createDir(tmpDir)
  var ed = createSynEdit(app.font)

  let bomPath = tmpDir / "bom.txt"
  const bomBytes = "\xEF\xBB\xBFhello\r\n"
  writeFile(bomPath, bomBytes)
  ed.loadFromFile(bomPath)
  check(ed.fullText == "hello\n", "UTF-8 BOM stripped from text")
  check(ed.encoding == "UTF-8 BOM" and ed.eol == "\r\n",
        "UTF-8 BOM encoding and CRLF detected")
  ed.saveToFile(bomPath)
  check(readFile(bomPath) == bomBytes, "UTF-8 BOM round-trips on save")

  let lePath = tmpDir / "le.txt"
  const leBytes = "\xFF\xFE\x41\x00\x2D\x4E\x0D\x00\x0A\x00"  # A中\r\n
  writeFile(lePath, leBytes)
  check(not isBinaryFile(lePath), "UTF-16 LE with BOM is text, not binary")
  ed.loadFromFile(lePath)
  check(ed.fullText == "A中\n", "UTF-16 LE decoded to UTF-8 text")
  check(ed.encoding == "UTF-16 LE" and ed.eol == "\r\n",
        "UTF-16 LE encoding and CRLF detected")
  ed.saveToFile(lePath)
  check(readFile(lePath) == leBytes, "UTF-16 LE round-trips on save")

  let bePath = tmpDir / "be.txt"
  const beBytes = "\xFE\xFF\x00\x41\x4E\x2D\x00\x0D\x00\x0A"  # A中\r\n
  writeFile(bePath, beBytes)
  ed.loadFromFile(bePath)
  check(ed.fullText == "A中\n" and ed.encoding == "UTF-16 BE",
        "UTF-16 BE decoded and detected")
  ed.saveToFile(bePath)
  check(readFile(bePath) == beBytes, "UTF-16 BE round-trips on save")

  let emojiPath = tmpDir / "emoji.txt"
  const emojiBytes = "\xFF\xFE\x3D\xD8\x00\xDE"  # UTF-16 LE 😀 (surrogate pair)
  writeFile(emojiPath, emojiBytes)
  ed.loadFromFile(emojiPath)
  check(ed.fullText == "😀", "UTF-16 surrogate pair decodes to one UTF-8 rune")
  ed.saveToFile(emojiPath)
  check(readFile(emojiPath) == emojiBytes, "UTF-16 surrogate pair round-trips")

  let binPath = tmpDir / "bin.dat"
  writeFile(binPath, "abc\x00def")
  check(isBinaryFile(binPath), "real binary file still rejected")
  removeDir(tmpDir)

# --- quitting with unsaved buffers prompts ----------------------------------
block:
  let idx = newEditor("quit dirty")
  app.buffers[idx].ed.markChanged()
  let id = app.buffers[idx].id
  let quitNow = app.dispatchInputEvent(Event(kind: QuitEvent), layout, editorLayout)
  check(not quitNow, "dirty quit is held for confirmation")
  check(app.dialogManager != nil and app.dialogManager.isModalActive(),
        "quit confirmation dialog is shown")
  discard app.dialogManager.handleInput(Event(kind: KeyDownEvent, key: KeyEsc))
  check(app.bufferIndexById(id) >= 0 and not app.quitRequested,
        "cancelling quit keeps app and buffer open")
  discard app.dispatchInputEvent(Event(kind: QuitEvent), layout, editorLayout)
  check(app.dialogManager.isModalActive(), "second quit asks again")
  let dlg = app.dialogManager.dialogs[^1]
  dlg.onResult(drDontSave)
  check(app.quitRequested, "discarding quit sets quitRequested")
  app.quitRequested = false

# --- encoding reload/convert through app -----------------------------------
block:
  let tmpDir = getTempDir() / "drift_enc_app_test_" & $getTime().toUnix()
  createDir(tmpDir)
  let gbkPath = tmpDir / "gbk.txt"
  const gbkBytes = "\xD6\xD0\xCE\xC4"  # 中文
  writeFile(gbkPath, gbkBytes)
  let gidx = app.openBuffer(gbkPath)
  check(gidx >= 0, "openBuffer accepts GBK file")
  check(app.buffers[gidx].ed.fullText == "中文", "GBK file auto-detected and decoded")
  check(app.buffers[gidx].ed.encoding == "GBK", "GBK encoding shown")

  check(app.reloadBufferWithEncoding(gidx, "Latin-1"), "explicit reload as Latin-1")
  check(app.buffers[gidx].ed.fullText == "ÖÐÎÄ", "Latin-1 reload decodes raw bytes")
  check(app.buffers[gidx].ed.encoding == "Latin-1", "reload updates encoding")
  check(not app.reloadBufferWithEncoding(gidx, "UTF-8"),
        "invalid explicit reload is rejected")
  check(app.buffers[gidx].ed.encoding == "Latin-1" and
        app.buffers[gidx].ed.fullText == "ÖÐÎÄ",
        "failed reload leaves buffer untouched")
  check(app.reloadBufferWithEncoding(gidx, "GBK"), "reload back to GBK")
  check(app.buffers[gidx].ed.fullText == "中文", "GBK reload restores text")

  check(not app.convertBufferEncoding(gidx, "Latin-1"),
        "conversion with unmappable characters is rejected")
  check(app.buffers[gidx].ed.encoding == "GBK" and
        not app.buffers[gidx].ed.changed,
        "failed conversion leaves encoding and dirty state unchanged")
  check(app.convertBufferEncoding(gidx, "UTF-8"), "convert GBK buffer to UTF-8")
  check(app.buffers[gidx].ed.encoding == "UTF-8" and
        app.buffers[gidx].ed.changed, "conversion marks buffer dirty")
  check(app.saveBuffer(gidx, silent = true), "save converted buffer")
  check(readFile(gbkPath) == "中文", "save writes UTF-8 bytes after conversion")

  let latinPath = tmpDir / "latin.txt"
  writeFile(latinPath, "caf\xE9\n")
  let lidx = app.openBuffer(latinPath)
  check(lidx >= 0 and app.buffers[lidx].ed.fullText == "café\n",
        "Latin-1 file opens with correct text")
  check(app.buffers[lidx].ed.encoding == "Latin-1", "Latin-1 encoding shown")
  removeDir(tmpDir)

# --- bracket/quote matching and jump command --------------------------------
block:
  app.config.bracketHighlight = true
  let idx = newEditor("\"hi\"")
  app.buffers[idx].ed.gotoOffset(0)
  app.updateBracketMatchMarkers()
  var marks = app.bufferMarkers[idx].sources[msBracketMatch]
  check(marks.len == 2 and marks[0].a == 0 and marks[1].a == 3,
        "quote pair is highlighted")
  let escapedIdx = newEditor("\"a\\\"b\"")
  app.buffers[escapedIdx].ed.gotoOffset(0)
  app.updateBracketMatchMarkers()
  marks = app.bufferMarkers[escapedIdx].sources[msBracketMatch]
  check(marks.len == 2 and marks[0].a == 0 and marks[1].a == 5,
        "escaped quote does not break quote pairing")

  let bracketIdx = newEditor("(a[b])")
  app.buffers[bracketIdx].ed.gotoOffset(0)
  check(app.commands.hasCommand("navigate.matchingBracket"),
        "navigate.matchingBracket is registered")
  app.commands.exec("navigate.matchingBracket")
  check(app.buffers[bracketIdx].ed.cursor == 5,
        "jump moves to matching closing bracket")
  app.commands.exec("navigate.matchingBracket")
  check(app.buffers[bracketIdx].ed.cursor == 0,
        "jump moves back to matching opening bracket")
  let quoteIdx = newEditor("\"abc\"")
  app.buffers[quoteIdx].ed.gotoOffset(0)
  app.commands.exec("navigate.matchingBracket")
  check(app.buffers[quoteIdx].ed.cursor == 4, "jump works for quotes")
  let unmatchedIdx = newEditor("(")
  app.buffers[unmatchedIdx].ed.gotoOffset(0)
  app.commands.exec("navigate.matchingBracket")
  check(app.buffers[unmatchedIdx].ed.cursor == 0,
        "unmatched bracket leaves cursor in place")

# --- smart indent hook ------------------------------------------------------
block:
  check(computeDriftIndent(IndentContext(lineText: "if x:",
    cursorOffset: 5, lang: langNim, tabSize: 2)) == "  ",
    "Nim colon indents one level")
  check(computeDriftIndent(IndentContext(lineText: "    if x:",
    cursorOffset: 9, lang: langPython, tabSize: 4)) == "        ",
    "Python keeps existing indent and adds one level")
  check(computeDriftIndent(IndentContext(lineText: "    return x",
    cursorOffset: 12, lang: langNim, tabSize: 4)) == "",
    "return outdents one level in Nim/Python")
  check(computeDriftIndent(IndentContext(lineText: "    break",
    cursorOffset: 9, lang: langPython, tabSize: 4)) == "",
    "break outdents one level in Python")
  check(computeDriftIndent(IndentContext(lineText: "  if (x) {",
    cursorOffset: 10, lang: langC, tabSize: 2)) == "    ",
    "C brace indents one level")
  check(computeDriftIndent(IndentContext(lineText: "plain",
    cursorOffset: 5, lang: langNim, tabSize: 2)) == "",
    "plain line keeps default indentation")

  let tmpDir = getTempDir() / "drift_indent_hook_test_" & $getTime().toUnix()
  createDir(tmpDir)
  let path = tmpDir / "sample.txt"
  writeFile(path, "if x:")
  app.config.autoIndent = true
  let idx = app.openBuffer(path)
  check(idx >= 0 and app.buffers[idx].ed.indentHook != nil,
        "opened editor buffer gets the drift indent hook")
  app.buffers[idx].ed.lang = langNim
  app.buffers[idx].ed.gotoPos(app.buffers[idx].ed.len)
  discard app.handleEditorInput(app.activePaneId, keyEvent(KeyEnter),
                                editorLayout, true)
  check(app.buffers[idx].ed.fullText == "if x:\n  ",
        "Enter uses the language-aware indent hook")
  removeDir(tmpDir)

# --- Option+Left/Right word movement (macOS) --------------------------------
block:
  let idx = newEditor("foo bar baz")
  let ed = addr app.buffers[idx].ed
  ed[].gotoOffset(0)
  discard app.handleEditorInput(app.activePaneId, keyEvent(KeyRight, {AltPressed}),
                                editorLayout, true)
  check(ed[].cursor == 3, "Option+Right moves to end of word, got: " & $ed[].cursor)
  discard app.handleEditorInput(app.activePaneId, keyEvent(KeyRight, {AltPressed}),
                                editorLayout, true)
  check(ed[].cursor == 7, "Option+Right skips to next word end, got: " & $ed[].cursor)
  discard app.handleEditorInput(app.activePaneId, keyEvent(KeyLeft, {AltPressed}),
                                editorLayout, true)
  check(ed[].cursor == 4, "Option+Left moves to start of word, got: " & $ed[].cursor)
  ed[].gotoOffset(0)
  discard app.handleEditorInput(app.activePaneId,
                                keyEvent(KeyRight, {AltPressed, ShiftPressed}),
                                editorLayout, true)
  check(ed[].getSelectedText() == "foo", "Option+Shift+Right selects the word")
  ed[].gotoOffset(ed[].len)
  discard app.handleEditorInput(app.activePaneId, keyEvent(KeyBackspace, {AltPressed}),
                                editorLayout, true)
  check(ed[].fullText() == "foo bar ",
        "Option+Backspace deletes the previous word, got: " & ed[].fullText())

# --- editor context menu ----------------------------------------------------
block:
  app.contextMenu = newContextMenu(app.uiFont)
  app.sidebarVisible = false
  app.showTerminal = false
  app.aiPanelVisible = false
  app.focus = afEditor
  let idx = newEditor("")
  let menuLayout = computeLayout(app.width, app.height, app.sidebarVisible,
                                 app.showTerminal, app.terminalHeight,
                                 app.sidebarWidth, app.aiPanelVisible,
                                 app.aiPanelWidth)
  let menuEditorLayout = app.editorLayoutFor(menuLayout.editor)
  let eb = app.paneEditorBounds(menuEditorLayout, app.activePaneId)
  proc openEditorMenu() =
    discard app.handleContextMenuAt(menuLayout, menuEditorLayout,
      Event(kind: MouseDownEvent, x: eb.x + 20, y: eb.y + 20,
            button: RightButton))
  proc menuItem(id: string): MenuItem =
    for it in app.contextMenu.items:
      if it.id == id: return it
    nil

  openEditorMenu()
  check(app.contextMenu.isVisible, "right-click in editor opens context menu")
  var menuIds: seq[string] = @[]
  for it in app.contextMenu.items:
    menuIds.add it.id
  for id in ["undo", "redo", "cut", "copy", "paste", "selectAll",
             "toggleComment", "findSelection", "goToDefinition"]:
    check(id in menuIds, id & " present in editor context menu")
  check(not menuItem("undo").isEnabled, "undo disabled on a fresh buffer")
  check(not menuItem("redo").isEnabled, "redo disabled on a fresh buffer")
  check(not menuItem("cut").isEnabled, "cut disabled without selection")
  check(not menuItem("copy").isEnabled, "copy disabled without selection")
  check(not menuItem("selectAll").isEnabled, "selectAll disabled on empty buffer")
  check(not menuItem("findSelection").isEnabled,
        "find selection disabled without selection")
  check(not menuItem("goToDefinition").isEnabled,
        "go to definition disabled without an LSP server")
  check(menuItem("toggleComment").isEnabled,
        "toggle comment enabled on an editable buffer")
  app.contextMenu.hideAll()

  discard app.handleEditorInput(app.activePaneId, textEvent("x"), editorLayout, true)
  openEditorMenu()
  check(menuItem("undo").isEnabled, "undo enabled after an edit")
  check(menuItem("selectAll").isEnabled, "selectAll enabled when buffer has text")
  check(not menuItem("cut").isEnabled, "cut still disabled without selection")
  app.contextMenu.hideAll()

  app.commands.exec("edit.selectAll")
  check(app.buffers[idx].ed.hasSelection(), "edit.selectAll command selects the buffer")
  openEditorMenu()
  check(menuItem("cut").isEnabled, "cut enabled with selection")
  check(menuItem("copy").isEnabled, "copy enabled with selection")
  check(menuItem("findSelection").isEnabled, "find selection enabled with selection")
  menuItem("toggleComment").action()
  check(app.buffers[idx].ed.fullText() == "# x",
        "toggle comment menu item runs the same command as Ctrl+/, got: " &
        app.buffers[idx].ed.fullText())
  openEditorMenu()
  check(menuItem("undo").isEnabled, "undo enabled after menu action")
  menuItem("undo").action()
  check(app.buffers[idx].ed.fullText() == "x",
        "undo menu item reverts the comment")
  openEditorMenu()
  check(menuItem("redo").isEnabled, "redo enabled after undo")
  menuItem("redo").action()
  check(app.buffers[idx].ed.fullText() == "# x", "redo menu item reapplies the comment")
  app.contextMenu.hideAll()

# --- shortcut bindings actually dispatch -----------------------------------
block:
  check(app.commands.keybindings.getOrDefault(({CtrlPressed}, KeyG)) == "navigate.gotoLine",
        "Ctrl+G resolves to Go to Line")
  check(app.commands.keybindings.getOrDefault(({CtrlPressed, ShiftPressed}, KeyF)) ==
          "search.findInWorkspace", "Ctrl+Shift+F bound to workspace search")
  check(app.commands.keybindings.getOrDefault(({ShiftPressed, AltPressed}, KeyF)) ==
          "editor.formatDocument", "Shift+Alt+F bound to format document")
  check(app.commands.keybindings.getOrDefault(({}, KeyF2)) == "editor.renameSymbol",
        "F2 bound to rename symbol")
  check(app.commands.keybindings.getOrDefault(({ShiftPressed}, KeyF12)) ==
          "editor.findReferences", "Shift+F12 bound to find references")
  check(app.commands.keybindings.getOrDefault(({}, KeyF12)) ==
          "editor.gotoDefinition", "F12 bound to go to definition")
  check(app.commands.keybindings.getOrDefault(({CtrlPressed}, KeyA)) ==
          "edit.selectAll", "Ctrl+A bound to select all")
  if app.commandPalette != nil:
    for cmd in app.commandPalette.commands:
      if cmd.id == "workbench.gotoSymbol" or cmd.id == "workbench.gotoSymbolInWorkspace":
        check(cmd.keybinding.len == 0, cmd.id & " no longer displays an occupied shortcut")

echo "All editor bug regression tests passed!"
