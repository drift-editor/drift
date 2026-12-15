import std/os
import uirelays/screen
import ../src/widgets/synedit
import ../src/editor/buffer_search
import ../src/ui/search_panel

proc assertEq[T](a, b: T, msg: string = "") =
  if a != b:
    echo "FAIL: ", msg, " expected ", b, " got ", a
    quit(1)

# --- Buffer matching semantics ---
let plain = findHits("abc abc abc", "abc", {ignoreCase})
assertEq(plain.len, 3, "plain hit count")
assertEq(plain[0].a, 0, "first hit start")
assertEq(plain[0].b, 2, "first hit end")
assertEq(findHits("aaaa", "aa", {ignoreCase}).len, 2, "non-overlapping hits")
assertEq(findHits("Foo foo", "foo", {ignoreCase}).len, 2, "ignore case")
assertEq(findHits("Foo foo", "foo", {}).len, 1, "case sensitive")
assertEq(findHits("foobar foo", "foo", {wordBoundary}).len, 1, "whole word")
assertEq(findHits("a b a", "a", {ignoreCase}).len, 2, "single letter word match")
assertEq(findHits("abc123", "\\d+", {useRegex}).len, 1, "regex hit")
assertEq(findHits("abc123", "\\d+", {useRegex})[0].a, 3, "regex start")

# --- Cursor-relative active hit and incremental replace/undo ---
var ed = createSynEdit(Font(0))
ed.setText("abc abc abc")
var bs: BufferSearch
bs.run(ed, "abc", {ignoreCase}, "xy")
assertEq(bs.hits.len, 3, "buffer hits")
assertEq(bs.active, 0, "active starts at first hit at cursor")
ed.gotoPos(4)
bs.run(ed, "abc", {ignoreCase}, "xy")
assertEq(bs.active, 1, "active starts at hit after cursor")
ed.gotoPos(0)
bs.run(ed, "abc", {ignoreCase}, "xy")

assertEq(bs.replaceActive(ed), true, "replace first")
assertEq(ed.fullText(), "xy abc abc", "first replacement applied")
assertEq(bs.hits.len, 2, "first hit removed")
assertEq(bs.hits[0].a, 3, "remaining hits shifted")
assertEq(bs.replaceActive(ed), true, "replace second")
assertEq(ed.fullText(), "xy xy abc", "second replacement applied")
ed.undo()
assertEq(ed.fullText(), "xy abc abc", "one undo reverts one replacement")
ed.redo()
assertEq(ed.fullText(), "xy xy abc", "redo works")
bs.version = ed.textVersion
ed.insertText("X ")
assertEq(bs.stale(ed), true, "external edit makes search stale")
assertEq(bs.replaceActive(ed), false, "stale search refuses replace")

# --- SearchPanel integration: cursor start, regex error, undoable replace ---
var editor = createSynEdit(Font(0))
editor.setText("abc abc abc")
var panel = newSearchPanel(Font(0), FontMetrics())
panel.findText = "abc"
panel.replaceText = "xy"
panel.mode = smCurrentFile
editor.gotoPos(4)
panel.findAll(addr editor)
assertEq(panel.matches.len, 3, "panel matches count")
assertEq(panel.currentMatchIndex, 1, "panel search starts at cursor")

assertEq(panel.replaceCurrent(addr editor), true, "panel replace current")
assertEq(editor.fullText(), "abc xy abc", "panel replacement text")
editor.undo()
assertEq(editor.fullText(), "abc abc abc", "panel replace undo")

panel.findAll(addr editor)
assertEq(panel.replaceAll(addr editor), 3, "panel replace all count")
assertEq(editor.fullText(), "xy xy xy", "panel replace all text")
editor.undo()
assertEq(editor.fullText(), "xy xy abc", "panel replace all is per-match undo")
assertEq(panel.matches.len, 0, "panel hits cleared after replace all")

panel.useRegex = true
panel.findText = "["
panel.findAll(addr editor)
assertEq(panel.errorText, "Invalid regex", "invalid regex reported")
assertEq(panel.matches.len, 0, "invalid regex has no matches")

echo "All buffer search tests passed!"
