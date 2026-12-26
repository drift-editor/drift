import std/times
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

# --- Regex bounds are exact and case sensitivity is honored ---
let reRange = findHits("abcdef", "bc", {useRegex})
assertEq(reRange.len, 1, "regex match count")
assertEq(reRange[0].a, 1, "regex inclusive start")
assertEq(reRange[0].b, 2, "regex inclusive end (no truncation)")
let digitHit = findHits("abc123", "\\d+", {useRegex})[0]
assertEq(digitHit.b - digitHit.a + 1, 3, "regex matchLen covers full \\d+ match")
assertEq(findHits("Foo foo FOO", "foo", {ignoreCase, useRegex}).len, 3, "regex honors ignoreCase")
assertEq(findHits("Foo foo FOO", "foo", {useRegex}).len, 1, "regex case sensitive default")
assertEq(findHits("ÄPFEL", "äpfel", {ignoreCase, useRegex}).len, 1, "regex unicode case folding via (*U)")
assertEq(findHits("foo foobar", "foo", {useRegex, wordBoundary}).len, 1, "regex whole word option")

# --- Single-character queries do not force whole-word matching ---
assertEq(findHits("cat a bar a2", "a", {}).len, 4, "single char query matches inside words by default")
assertEq(findHits("cat a bar a2", "a", {wordBoundary}).len, 1, "single char query with whole word")

# --- Regex replacement with $groups, optional groups, and template edits ---
proc newRegexReplacePanel(query, repl: string; ed: ptr SynEdit): SearchPanel =
  result = newSearchPanel(Font(0), FontMetrics())
  result.mode = smCurrentFile
  result.useRegex = true
  result.findText = query
  result.replaceText = repl
  result.findAll(ed)

var reEd = createSynEdit(Font(0))
reEd.setText("abc-12 def-34")
var rp = newRegexReplacePanel("(\\w+)-(\\d+)", "$2:$1", addr reEd)
assertEq(rp.matches.len, 2, "regex groups find both matches")
assertEq(rp.replaceAll(addr reEd), 2, "regex replace all count")
assertEq(reEd.fullText(), "12:abc 34:def", "regex $1/$2 per-match expansion")

reEd.setText("abc-12")
rp = newRegexReplacePanel("(?<w>\\w+)-(?<n>\\d+)", "${w}/$n/$0", addr reEd)
discard rp.replaceAll(addr reEd)
assertEq(reEd.fullText(), "abc/12/abc-12", "named, numeric and $0 expansion")

reEd.setText("b ab")
rp = newRegexReplacePanel("(a)?b", "[$1]", addr reEd)
discard rp.replaceAll(addr reEd)
assertEq(reEd.fullText(), "[] [a]", "unmatched optional group expands to empty without Defect crash")

reEd.setText("b")
rp = newRegexReplacePanel("(b)", "$1$$$99$99999999999999999999", addr reEd)
discard rp.replaceAll(addr reEd)
assertEq(reEd.fullText(), "b$$99$99999999999999999999", "literal dollar and unknown group refs never crash")

reEd.setText("b")
rp = newRegexReplacePanel("(?<w>b)", "$w", addr reEd)
rp.replaceText = "X$w"
discard rp.replaceCurrent(addr reEd)
assertEq(reEd.fullText(), "Xb", "replaceText edited after find uses updated template")

reEd.setText("ab")
rp = newRegexReplacePanel("(a)(b)", "", addr reEd)
discard rp.replaceCurrent(addr reEd)
assertEq(reEd.fullText(), "", "empty replacement deletes match")

reEd.setText("aa")
var plainPanel = newSearchPanel(Font(0), FontMetrics())
plainPanel.mode = smCurrentFile
plainPanel.findText = "a"
plainPanel.replaceText = "$1"
plainPanel.findAll(addr reEd)
discard plainPanel.replaceAll(addr reEd)
assertEq(reEd.fullText(), "$1$1", "non-regex replacement keeps $ literal")

# --- Catastrophic regex backtracking is bounded by match limit ---
var limitEd = createSynEdit(Font(0))
limitEd.setText("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" & "b")
var limitPanel = newSearchPanel(Font(0), FontMetrics())
limitPanel.mode = smCurrentFile
limitPanel.useRegex = true
limitPanel.findText = "(a+)+$"
let t0 = times.cpuTime()
limitPanel.findAll(addr limitEd)
let elapsedSec = times.cpuTime() - t0
assertEq(limitPanel.matches.len, 0, "ReDoS pattern yields no completed hits")
assertEq(limitPanel.errorText.len > 0, true, "ReDoS limit surfaces error text")
assertEq(elapsedSec < 5.0, true, "match limit aborts ReDoS quickly")

echo "All buffer search tests passed!"
