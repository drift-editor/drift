import ../src/ui/dialog
import uirelays

proc assertEq[T](a, b: T, msg: string = "") =
  if a != b:
    echo "FAIL: ", msg, " expected ", b, " got ", a
    quit(1)

proc makeTextEvent(s: string): Event =
  var event = Event(kind: TextInputEvent)
  for i in 0 ..< min(s.len, event.text.len):
    event.text[i] = s[i]
  event

let editMod = when defined(macosx): GuiPressed else: CtrlPressed
var input = newInputDialog("Rename File", "Enter new name:", default(Font))
input.text = "report.txt"
input.show()
assertEq(input.cursorPos, input.text.len, "show places caret at end")
assertEq(input.selectionStart, input.cursorPos, "show starts without a selection")

discard input.handleInput(Event(kind: KeyDownEvent, key: KeyA, mods: {editMod}))
assertEq(input.selectionStart, 0, "select all starts at beginning")
assertEq(input.selectionEnd, input.text.len, "select all ends at end")
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyC, mods: {editMod}))
assertEq(getClipboardText(), "report.txt", "copy uses selected text")

putClipboardText("notes.md")
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyV, mods: {editMod}))
assertEq(input.text, "notes.md", "paste replaces selection")
assertEq(input.selectionStart, input.selectionEnd, "paste collapses selection")

discard input.handleInput(Event(kind: KeyDownEvent, key: KeyHome, mods: {}))
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyRight, mods: {ShiftPressed}))
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyRight, mods: {ShiftPressed}))
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyRight, mods: {ShiftPressed}))
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyRight, mods: {ShiftPressed}))
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyRight, mods: {ShiftPressed}))
assertEq(input.selectionStart, 0, "shift selection start")
assertEq(input.selectionEnd, 5, "shift selection end")
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyX, mods: {editMod}))
assertEq(input.text, ".md", "cut removes selection")
assertEq(getClipboardText(), "notes", "cut updates clipboard")

discard input.handleInput(Event(kind: KeyDownEvent, key: KeyV, mods: {editMod}))
assertEq(input.text, "notes.md", "paste inserts at caret")
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyA, mods: {editMod}))
discard input.handleInput(makeTextEvent("你"))
assertEq(input.text, "你", "typing replaces selection")
discard input.handleInput(makeTextEvent("好"))
assertEq(input.text, "你好", "Unicode text input")
assertEq(input.cursorPos, 6, "Unicode caret uses byte offsets")

discard input.handleInput(Event(kind: KeyDownEvent, key: KeyLeft, mods: {}))
assertEq(input.cursorPos, 3, "left moves over one Unicode codepoint")
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyLeft, mods: {ShiftPressed}))
assertEq(input.selectionStart, 0, "Unicode selection start")
assertEq(input.selectionEnd, 3, "Unicode selection end")
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyBackspace, mods: {}))
assertEq(input.text, "好", "backspace deletes selected Unicode text")

discard input.handleInput(Event(kind: KeyDownEvent, key: KeyHome, mods: {}))
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyDelete, mods: {}))
assertEq(input.text, "", "delete removes Unicode codepoint at caret")
assertEq(input.cursorPos, 0, "delete leaves caret at start")

input.text = "abc"
input.show()
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyLeft, mods: {}))
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyLeft, mods: {ShiftPressed}))
assertEq(input.selectionStart, 1, "selection remains anchored")
assertEq(input.selectionEnd, 2, "selection follows caret")
discard input.handleInput(Event(kind: KeyDownEvent, key: KeyLeft, mods: {}))
assertEq(input.cursorPos, 1, "left collapses selection to start")
assertEq(input.selectionStart, input.selectionEnd, "collapsed selection is empty")

echo "All input dialog tests passed!"
