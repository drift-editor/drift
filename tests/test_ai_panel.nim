import ../src/ui/ai_panel
import uirelays

proc assertEq[T](a, b: T, msg: string = "") =
  if a != b:
    echo "FAIL: ", msg, " expected ", b, " got ", a
    quit(1)

# --- newAIPanel defaults ---
var panel = newAIPanel()
assertEq(panel.messages.len, 0, "new panel has no messages")
assertEq(panel.inputText, "", "new panel input empty")
assertEq(panel.cursorPos, 0, "new panel cursor at 0")
assertEq(panel.isStreaming, false, "new panel not streaming")
assertEq(panel.placeholder, "Ask AI...", "default placeholder")

# --- sendCurrentMessage ---
var sentText = ""
panel.onSend = proc(text: string) =
  sentText = text

panel.inputText = "Hello, AI"
panel.cursorPos = panel.inputText.len
panel.sendCurrentMessage()
assertEq(panel.messages.len, 1, "one message after send")
assertEq(panel.messages[0].role, "user", "message role is user")
assertEq(panel.messages[0].content, "Hello, AI", "message content")
assertEq(panel.inputText, "", "input cleared")
assertEq(panel.cursorPos, 0, "cursor reset")
assertEq(sentText, "Hello, AI", "onSend callback received text")

# --- appendText / finalizeMessage ---
panel.appendText("Hello")
assertEq(panel.messages.len, 2, "assistant message created")
assertEq(panel.messages[^1].role, "assistant", "assistant role")
assertEq(panel.messages[^1].content, "Hello", "first chunk")
assertEq(panel.isStreaming, true, "streaming after append")

panel.appendText(" world")
assertEq(panel.messages[^1].content, "Hello world", "chunk appended")

panel.finalizeMessage()
assertEq(panel.isStreaming, false, "not streaming after finalize")

# --- clearChat ---
panel.clearChat()
assertEq(panel.messages.len, 0, "messages cleared")
assertEq(panel.inputText, "", "input cleared")
assertEq(panel.cursorPos, 0, "cursor reset")
assertEq(panel.isStreaming, false, "streaming cleared")

# --- placeholder customization ---
var panel2 = newAIPanel("Ask Kimi...")
assertEq(panel2.placeholder, "Ask Kimi...", "custom placeholder")

# --- copyLastAssistantMessage ---
var panel3 = newAIPanel()
panel3.messages.add(ChatMessage(role: "user", content: "question"))
panel3.messages.add(ChatMessage(role: "assistant", content: "answer"))
assertEq(panel3.copyLastAssistantMessage(), true, "copy found assistant")
assertEq(getClipboardText(), "answer", "clipboard has answer")
assertEq(panel3.copyMessageAt(0), true, "copy user message")
assertEq(getClipboardText(), "question", "clipboard has question")
assertEq(panel3.copyMessageAt(-1), false, "invalid index fails")
assertEq(panel3.copyLastAssistantMessage(), true, "still copies assistant")
assertEq(getClipboardText(), "answer", "clipboard has answer again")

# --- empty panel copy ---
var panel4 = newAIPanel()
assertEq(panel4.copyLastAssistantMessage(), false, "no assistant to copy")

# --- whitespace-only send is ignored ---
var panel5 = newAIPanel()
var called = false
panel5.onSend = proc(text: string) = called = true
panel5.inputText = "   \n  "
panel5.sendCurrentMessage()
assertEq(called, false, "whitespace-only input not sent")
assertEq(panel5.messages.len, 0, "no message added")

# --- plus icon opens agent selection menu ---
var panel6 = newAIPanel()
var agentMenuX, agentMenuY = -1
panel6.onAgentMenu = proc(x, y: int) =
  agentMenuX = x
  agentMenuY = y
let bounds6 = rect(0, 0, 300, 400)
let plusEvent = Event(kind: MouseDownEvent, x: 278, y: 16, button: LeftButton)
let handled6 = panel6.handleMouse(plusEvent, bounds6)
assertEq(handled6, true, "plus click handled")
assertEq(agentMenuX, 278, "agent menu callback x")
assertEq(agentMenuY, 16, "agent menu callback y")

# --- UTF-8 / CJK input handling ---
var panel7 = newAIPanel()
panel7.focused = true
let cjkText = "你好世界"
# TextInputEvent carries one UTF-8 codepoint (up to 4 bytes) per event.
proc makeTextEvent(s: string): Event =
  var ev = Event(kind: TextInputEvent)
  for i in 0 ..< min(s.len, 4):
    ev.text[i] = s[i]
  ev

for cp in ["你", "好", "世", "界"]:
  discard panel7.handleTextInput(makeTextEvent(cp))
assertEq(panel7.inputText, cjkText, "CJK text inserted")
assertEq(panel7.cursorPos, cjkText.len, "cursor after CJK is byte length")

# Move cursor left by one character (one CJK rune = 3 bytes)
discard panel7.handleKey(Event(kind: KeyDownEvent, key: KeyLeft, mods: {}))
assertEq(panel7.cursorPos, cjkText.len - 3, "left arrow moves one rune boundary")

# Backspace removes the whole rune before cursor
discard panel7.handleKey(Event(kind: KeyDownEvent, key: KeyBackspace, mods: {}))
assertEq(panel7.inputText, "你好界", "backspace removes one CJK rune")
assertEq(panel7.cursorPos, cjkText.len - 6, "cursor after backspace")

# Delete removes the rune at cursor
panel7.inputText = "你好世界"
panel7.cursorPos = 3
discard panel7.handleKey(Event(kind: KeyDownEvent, key: KeyDelete, mods: {}))
assertEq(panel7.inputText, "你世界", "delete removes CJK rune at cursor")

# Right arrow moves to next rune boundary
panel7.cursorPos = 0
discard panel7.handleKey(Event(kind: KeyDownEvent, key: KeyRight, mods: {}))
assertEq(panel7.cursorPos, 3, "right arrow moves one rune boundary")

proc keyEvent(key: KeyCode; mods: set[Modifier] = {}): Event =
  Event(kind: KeyDownEvent, key: key, mods: mods)

proc textEvent(s: string): Event =
  var ev = Event(kind: TextInputEvent)
  for i in 0 ..< min(s.len, 4):
    ev.text[i] = s[i]
  ev

# --- edit chords are always consumed by the composer (#54) -----------------
block:
  putClipboardText("")
  var p = newAIPanel()
  p.focused = true
  for mods in [{CtrlPressed}, {GuiPressed}]:
    assertEq(p.handleKey(keyEvent(KeyZ, mods)), true, "undo chord consumed")
    assertEq(p.handleKey(keyEvent(KeyY, mods)), true, "redo chord consumed")
    assertEq(p.handleKey(keyEvent(KeyX, mods)), true, "cut chord consumed")
    assertEq(p.handleKey(keyEvent(KeyC, mods)), true, "copy chord consumed")
    assertEq(p.handleKey(keyEvent(KeyV, mods)), true, "paste chord consumed")
    assertEq(p.handleKey(keyEvent(KeyA, mods)), true, "select-all chord consumed")
  assertEq(p.inputText, "", "consumed chords with empty clipboard do not edit")
  assertEq(p.handleKey(keyEvent(KeyA, {CtrlPressed, ShiftPressed})), false,
           "Ctrl+Shift+A is left for the global toggle-panel shortcut")

# --- composer undo/redo is independent from the editor (#54) ---------------
block:
  putClipboardText("")
  var p = newAIPanel()
  p.focused = true
  discard p.handleTextInput(textEvent("a"))
  discard p.handleTextInput(textEvent("b"))
  discard p.handleTextInput(textEvent("c"))
  assertEq(p.inputText, "abc", "typing inserted text")
  assertEq(p.handleKey(keyEvent(KeyZ, {CtrlPressed})), true, "undo consumed")
  assertEq(p.inputText, "", "typing run coalesces into one undo step")
  assertEq(p.handleKey(keyEvent(KeyZ, {CtrlPressed})), true, "undo at empty history still consumed")
  assertEq(p.inputText, "", "undo at empty history is a no-op")
  assertEq(p.handleKey(keyEvent(KeyZ, {CtrlPressed, ShiftPressed})), true, "redo chord consumed")
  assertEq(p.inputText, "abc", "Shift+Ctrl+Z redoes the run")
  discard p.handleKey(keyEvent(KeyZ, {CtrlPressed}))
  assertEq(p.inputText, "", "undo again")
  assertEq(p.handleKey(keyEvent(KeyY, {CtrlPressed})), true, "Ctrl+Y redo consumed")
  assertEq(p.inputText, "abc", "Ctrl+Y redoes the run")
  # A cursor move breaks coalescing so the next edit is a separate step.
  discard p.handleKey(keyEvent(KeyLeft))
  discard p.handleTextInput(textEvent("!"))
  assertEq(p.inputText, "ab!c", "typing after cursor move")
  discard p.handleKey(keyEvent(KeyZ, {GuiPressed}))
  assertEq(p.inputText, "abc", "second undo step only removes the separate edit")
  # Sending resets the composer history.
  p.inputText = "send me"
  p.cursorPos = p.inputText.len
  p.sendCurrentMessage()
  assertEq(p.handleKey(keyEvent(KeyZ, {CtrlPressed})), true, "undo after send consumed")
  assertEq(p.inputText, "", "sent prompt cannot be undone back into the composer")

# --- composer clipboard/cut/paste actions -----------------------------------
block:
  var p = newAIPanel()
  p.focused = true
  p.inputText = "hello world"
  p.cursorPos = p.inputText.len
  p.selectionStart = 0
  p.selectionEnd = 5
  assertEq(p.copyInputSelection(), true, "copy returns true with selection")
  assertEq(getClipboardText(), "hello", "selection copied")
  assertEq(p.cutInputSelection(), true, "cut returns true with selection")
  assertEq(p.inputText, " world", "cut removes selection")
  assertEq(p.cursorPos, 0, "caret at cut start")
  discard p.handleKey(keyEvent(KeyZ, {CtrlPressed}))
  assertEq(p.inputText, "hello world", "undo restores cut text")
  discard p.handleKey(keyEvent(KeyY, {CtrlPressed}))
  assertEq(p.inputText, " world", "redo re-applies cut")
  putClipboardText("XY")
  assertEq(p.handleKey(keyEvent(KeyV, {CtrlPressed})), true, "paste chord consumed")
  assertEq(p.inputText, "XY world", "paste inserts clipboard at caret")
  discard p.handleKey(keyEvent(KeyA, {CtrlPressed}))
  assertEq(p.selectionStart, 0, "select all start")
  assertEq(p.selectionEnd, p.inputText.len, "select all end")
  discard p.handleTextInput(textEvent("z"))
  assertEq(p.inputText, "z", "typing replaces selection")
  discard p.handleKey(keyEvent(KeyZ, {CtrlPressed}))
  assertEq(p.inputText, "XY world", "undo restores replaced selection")
  assertEq(p.selectionStart, 0, "undo restores selection start")
  assertEq(p.selectionEnd, 8, "undo restores selection end")

# --- multiline navigation: Up/Down, per-line Home/End, word nav (#55) ------
block:
  var p = newAIPanel()
  p.focused = true
  p.inputText = "alpha beta\ngamma delta\nomega"
  p.cursorPos = p.inputText.len
  # line starts: 0, 11, 23
  discard p.handleKey(keyEvent(KeyHome))
  assertEq(p.cursorPos, 23, "Home moves to the start of the current line")
  discard p.handleKey(keyEvent(KeyUp))
  assertEq(p.cursorPos, 11, "Up moves to the previous line")
  discard p.handleKey(keyEvent(KeyEnd))
  assertEq(p.cursorPos, 22, "End moves to the end of the current line")
  discard p.handleKey(keyEvent(KeyDown))
  assertEq(p.cursorPos, 23, "Down moves to the next line")
  discard p.handleKey(keyEvent(KeyEnd))
  assertEq(p.cursorPos, 28, "End on last line")
  discard p.handleKey(keyEvent(KeyHome, {ShiftPressed}))
  assertEq(p.selectionStart, 23, "Shift+Home selects to line start")
  assertEq(p.selectionEnd, 28, "Shift+Home selection end")
  assertEq(p.cursorPos, 23, "Shift+Home moves caret to line start")
  discard p.handleKey(keyEvent(KeyLeft))
  assertEq(p.cursorPos, 23, "Left collapses selection to its start")
  # Ctrl+Home / Ctrl+End jump to the whole prompt boundaries.
  discard p.handleKey(keyEvent(KeyHome, {CtrlPressed}))
  assertEq(p.cursorPos, 0, "Ctrl+Home goes to prompt start")
  discard p.handleKey(keyEvent(KeyEnd, {CtrlPressed}))
  assertEq(p.cursorPos, 28, "Ctrl+End goes to prompt end")

  # Word navigation (Ctrl or Alt modifiers).
  p.selectionStart = 0
  p.selectionEnd = 0
  p.cursorPos = 28
  discard p.handleKey(keyEvent(KeyLeft, {CtrlPressed}))
  assertEq(p.cursorPos, 23, "Ctrl+Left to start of word")
  discard p.handleKey(keyEvent(KeyLeft, {AltPressed}))
  assertEq(p.cursorPos, 17, "Alt+Left skips newline and previous word")
  discard p.handleKey(keyEvent(KeyLeft, {CtrlPressed}))
  assertEq(p.cursorPos, 11, "Ctrl+Left reaches start of previous line")
  p.cursorPos = 0
  discard p.handleKey(keyEvent(KeyRight, {CtrlPressed}))
  assertEq(p.cursorPos, 5, "Ctrl+Right to end of first word")
  discard p.handleKey(keyEvent(KeyRight, {CtrlPressed}))
  assertEq(p.cursorPos, 10, "Ctrl+Right to end of second word")
  discard p.handleKey(keyEvent(KeyRight, {CtrlPressed}))
  assertEq(p.cursorPos, 16, "Ctrl+Right across newline")

  # Shift+word selects the traversed words.
  p.selectionStart = 0
  p.selectionEnd = 0
  p.cursorPos = 0
  discard p.handleKey(keyEvent(KeyRight, {CtrlPressed, ShiftPressed}))
  assertEq(p.selectionStart, 0, "Shift+Ctrl+Right anchor")
  assertEq(p.selectionEnd, 5, "Shift+Ctrl+Right selects first word")

  # Shift+Enter inserts a newline at the caret and is undoable.
  p.cursorPos = 5
  p.selectionStart = 5
  p.selectionEnd = 5
  discard p.handleKey(keyEvent(KeyEnter, {ShiftPressed}))
  assertEq(p.inputText, "alpha\n beta\ngamma delta\nomega", "Shift+Enter inserts newline")
  assertEq(p.cursorPos, 6, "caret after inserted newline")
  discard p.handleKey(keyEvent(KeyZ, {CtrlPressed}))
  assertEq(p.inputText, "alpha beta\ngamma delta\nomega", "inserted newline can be undone")

  # Backspace on selection removes the selection.
  p.selectionStart = 0
  p.selectionEnd = 5
  p.cursorPos = 5
  discard p.handleKey(keyEvent(KeyBackspace))
  assertEq(p.inputText, " beta\ngamma delta\nomega", "Backspace deletes selection")
  assertEq(p.cursorPos, 0, "caret after selection delete")

  # Up on the first line is a consumed no-op.
  p.cursorPos = 2
  p.selectionStart = 2
  p.selectionEnd = 2
  assertEq(p.handleKey(keyEvent(KeyUp)), true, "Up at top consumed")
  assertEq(p.cursorPos, 2, "Up at top keeps caret")

echo "All AI panel tests passed!"
