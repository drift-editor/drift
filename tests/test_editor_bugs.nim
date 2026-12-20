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
  if app.commandPalette != nil:
    for cmd in app.commandPalette.commands:
      if cmd.id == "workbench.gotoSymbol" or cmd.id == "workbench.gotoSymbolInWorkspace":
        check(cmd.keybinding.len == 0, cmd.id & " no longer displays an occupied shortcut")

echo "All editor bug regression tests passed!"
