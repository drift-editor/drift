import std/[os, unicode]
import uirelays/coords
import uirelays/screen
import uirelays/input
import widgets/synedit
import ../src/ui/search_panel
import ../src/widgets/widgets
import ../src/app/app_layout
import ../src/core/config

proc assertEq[T](a, b: T, msg: string = "") =
  if a != b:
    echo "FAIL: ", msg, " expected ", b, " got ", a
    quit(1)

# --- History deduplication and cap ---
var panel = newSearchPanel(Font(0), FontMetrics())

panel.pushSearchHistory("alpha")
assertEq(panel.searchHistory, @["alpha"], "first history entry")

panel.pushSearchHistory("beta")
assertEq(panel.searchHistory, @["alpha", "beta"], "second history entry")

panel.pushSearchHistory("alpha")
assertEq(panel.searchHistory, @["beta", "alpha"], "duplicate moves to end")

panel.pushSearchHistory("")
assertEq(panel.searchHistory, @["beta", "alpha"], "empty query not stored")

for i in 1..20:
  panel.pushSearchHistory("q" & $i)
assertEq(panel.searchHistory.len, 20, "history capped at 20")
assertEq(panel.searchHistory[0], "q1", "oldest entry evicted")
assertEq(panel.searchHistory[^1], "q20", "newest entry kept")

# --- Counter formatting ---
var counterPanel = newSearchPanel(Font(0), FontMetrics())
counterPanel.mode = smCurrentFile
counterPanel.matches = @[FileMatch(a: 0, b: 3), FileMatch(a: 5, b: 8)]
counterPanel.currentMatchIndex = 0
assertEq(counterPanel.formatSearchCounter(), "1/2", "file counter first match")

counterPanel.currentMatchIndex = 1
assertEq(counterPanel.formatSearchCounter(), "2/2", "file counter second match")

counterPanel.matches.setLen(0)
counterPanel.currentMatchIndex = -1
assertEq(counterPanel.formatSearchCounter(), "0/0", "file counter no matches")

counterPanel.mode = smWorkspace
counterPanel.workspaceMatches = @[WorkspaceMatch(path: "a", line: 0, col: 0, matchLen: 1, preview: "a")]
assertEq(counterPanel.formatSearchCounter(), "1 results", "workspace counter one result")

counterPanel.workspaceMatches.setLen(0)
assertEq(counterPanel.formatSearchCounter(), "0 results", "workspace counter no results")

counterPanel.errorText = "No workspace open"
assertEq(counterPanel.formatSearchCounter(), "No workspace open", "error takes precedence")

# --- Config load/save round-trip ---
var cfg = defaultConfig()
cfg.searchCaseSensitive = true
cfg.searchUseRegex = true
cfg.searchWholeWord = true
cfg.searchHistory = @["old", "newer"]
cfg.searchRememberOptions = true

var cfgPanel = newSearchPanel(Font(0), FontMetrics())
loadSearchState(cfgPanel, cfg)
assertEq(cfgPanel.caseSensitive, true, "load case sensitive")
assertEq(cfgPanel.useRegex, true, "load use regex")
assertEq(cfgPanel.wholeWord, true, "load whole word")
assertEq(cfgPanel.searchHistory, @["old", "newer"], "load history")
assertEq(cfgPanel.findText, "newer", "load last history as initial query")

cfgPanel.findText = "updated"
cfgPanel.pushSearchHistory(cfgPanel.findText)
saveSearchState(cfgPanel, cfg)
assertEq(cfg.searchHistory[^1], "updated", "save writes history")
assertEq(cfg.searchCaseSensitive, true, "save writes case sensitive")

# --- History cycling does not add duplicates ---
var cyclePanel = newSearchPanel(Font(0), FontMetrics())
cyclePanel.searchHistory = @["one", "two", "three"]
cyclePanel.historyIndex = cyclePanel.searchHistory.high
cyclePanel.findText = "three"
# Simulating Alt+Up twice should move to "two" then "one" without changing history.
cyclePanel.cycleSearchHistory(nil, -1)
assertEq(cyclePanel.findText, "two", "alt-up moves to previous history")
assertEq(cyclePanel.searchHistory.len, 3, "history unchanged by cycling")
cyclePanel.cycleSearchHistory(nil, -1)
assertEq(cyclePanel.findText, "one", "alt-up moves to oldest history")
cyclePanel.cycleSearchHistory(nil, 1)
assertEq(cyclePanel.findText, "two", "alt-down moves to newer history")

# --- Inline file search navigation and code positioning ---
var editor = createSynEdit(Font(0))
var source = ""
for i in 0 ..< 30:
  source.add("line " & $i & (if i == 20: " needle" else: "") & "\L")
source.add("needle again")
editor.setText(source)
editor.span = 5

var inlinePanel = newSearchPanel(Font(0), FontMetrics())
inlinePanel.findText = "needle"
inlinePanel.findCursor = inlinePanel.findText.len
inlinePanel.showInline(addr editor)
assertEq(inlinePanel.isVisible, true, "inline search is visible")
assertEq(inlinePanel.inline, true, "inline presentation enabled")
assertEq(inlinePanel.mode, smCurrentFile, "inline search uses current file")
assertEq(inlinePanel.matches.len, 2, "inline search finds all matches")
assertEq(inlinePanel.currentMatchIndex, 0, "inline search selects first match")
assertEq(editor.currentLine, 20, "search moves cursor to matching line")
assertEq(editor.firstLine > 0, true, "search scrolls matching line into view")

discard inlinePanel.handleInput(addr editor, Event(kind: KeyDownEvent, key: KeyEnter, mods: {}))
assertEq(inlinePanel.currentMatchIndex, 1, "enter moves to next match")
assertEq(editor.currentLine, 30, "next match updates cursor line")
discard inlinePanel.handleInput(addr editor, Event(kind: KeyDownEvent, key: KeyEnter, mods: {ShiftPressed}))
assertEq(inlinePanel.currentMatchIndex, 0, "shift-enter moves to previous match")
discard inlinePanel.handleInput(addr editor, Event(kind: KeyDownEvent, key: KeyF3, mods: {}))
assertEq(inlinePanel.currentMatchIndex, 1, "F3 moves to next match")
discard inlinePanel.handleInput(addr editor, Event(kind: KeyDownEvent, key: KeyF3, mods: {ShiftPressed}))
assertEq(inlinePanel.currentMatchIndex, 0, "shift-F3 moves to previous match")

let editMod = when defined(macosx): GuiPressed else: CtrlPressed
discard inlinePanel.handleInput(addr editor, Event(kind: KeyDownEvent, key: KeyG, mods: {editMod}))
assertEq(inlinePanel.currentMatchIndex, 1, "cmd/ctrl-G moves to next match")
discard inlinePanel.handleInput(addr editor, Event(kind: KeyDownEvent, key: KeyG, mods: {editMod, ShiftPressed}))
assertEq(inlinePanel.currentMatchIndex, 0, "shift-cmd/ctrl-G moves to previous match")

let oldCaseSensitive = inlinePanel.caseSensitive
discard inlinePanel.handleInput(addr editor, Event(kind: KeyDownEvent, key: KeyC, mods: {AltPressed}))
assertEq(inlinePanel.caseSensitive, not oldCaseSensitive, "alt-C toggles case sensitivity")

discard inlinePanel.handleInput(addr editor, Event(kind: KeyDownEvent, key: KeyEsc, mods: {}))
assertEq(inlinePanel.isVisible, false, "escape closes inline search")
assertEq(inlinePanel.inline, false, "closing resets inline presentation")

inlinePanel.findText = "needle"
inlinePanel.matches.setLen(0)
inlinePanel.currentMatchIndex = -1
inlinePanel.findNext(addr editor)
assertEq(inlinePanel.currentMatchIndex, 0, "first next does not skip first match")

inlinePanel.show(addr editor)
assertEq(inlinePanel.inline, false, "sidebar search uses sidebar presentation")
inlinePanel.showInline(addr editor)
inlinePanel.findText = "custom query"
inlinePanel.showInline(addr editor)
assertEq(inlinePanel.findText, "custom query", "refocusing inline search preserves query")

# --- Sidebar child component hit targets match rendered layout ---
proc rectCenter(r: coords.Rect): coords.Point = point(r.x + r.w div 2, r.y + r.h div 2)
proc overlaps(a, b: coords.Rect): bool =
  a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h

var hitPanel = newSearchPanel(Font(0), FontMetrics())
hitPanel.isVisible = true
hitPanel.mode = smCurrentFile
hitPanel.findText = "needle"
hitPanel.findCursor = hitPanel.findText.len
let bounds = rect(100, 100, 320, 500)
var L = sidebarLayout(hitPanel, bounds)

# Sibling controls must not overlap each other.
assertEq(overlaps(L.caseToggle, L.regexToggle), false, "case and regex toggles do not overlap")
assertEq(overlaps(L.regexToggle, L.wordToggle), false, "regex and word toggles do not overlap")
assertEq(overlaps(L.findClear, L.caseToggle), false, "find clear button does not overlap toggles")
assertEq(overlaps(L.fileTab, L.wsTab), false, "mode tabs do not overlap")
assertEq(overlaps(L.replaceBtn, L.replaceAllBtn), false, "replace buttons do not overlap")
assertEq(L.prevBtn.y, L.replaceAllBtn.y, "action buttons share row alignment")
assertEq(L.prevBtn.h, L.replaceAllBtn.h, "action buttons share height")

# Header buttons: clear on the left, refresh on the right (matching hit IDs).
hitPanel.findText = "keep"
discard hitPanel.handleMouse(nil, Event(kind: MouseDownEvent, x: rectCenter(L.headerRefresh).x,
                                        y: rectCenter(L.headerRefresh).y), bounds)
assertEq(hitPanel.hoveredButton, 11, "rightmost header button is refresh")
assertEq(hitPanel.findText, "keep", "refresh header button preserves query")

discard hitPanel.handleMouse(nil, Event(kind: MouseDownEvent, x: rectCenter(L.headerClear).x,
                                        y: rectCenter(L.headerClear).y), bounds)
assertEq(hitPanel.hoveredButton, 12, "left header button is clear")
assertEq(hitPanel.findText, "", "header clear button resets query")
assertEq(hitPanel.findCursor, 0, "header clear button resets cursor")

# In-input clear button sits where it is drawn and resets cursor.
hitPanel.findText = "needle"
hitPanel.findCursor = hitPanel.findText.len
L = sidebarLayout(hitPanel, bounds)
discard hitPanel.handleMouse(nil, Event(kind: MouseDownEvent, x: rectCenter(L.findClear).x,
                                        y: rectCenter(L.findClear).y), bounds)
assertEq(hitPanel.hoveredButton, 5, "input clear button hit ID matches rendered rect")
assertEq(hitPanel.findText, "", "input clear button clears query")
assertEq(hitPanel.findCursor, 0, "input clear button resets cursor")

# Toggles inside find input.
L = sidebarLayout(hitPanel, bounds)
let oldCase = hitPanel.caseSensitive
discard hitPanel.handleMouse(nil, Event(kind: MouseDownEvent, x: rectCenter(L.caseToggle).x,
                                        y: rectCenter(L.caseToggle).y), bounds)
assertEq(hitPanel.hoveredButton, 6, "case toggle hit ID")
assertEq(hitPanel.caseSensitive, not oldCase, "case toggle flips option")

discard hitPanel.handleMouse(nil, Event(kind: MouseDownEvent, x: rectCenter(L.regexToggle).x,
                                        y: rectCenter(L.regexToggle).y), bounds)
assertEq(hitPanel.hoveredButton, 7, "regex toggle hit ID")
assertEq(hitPanel.useRegex, true, "regex toggle flips option")

discard hitPanel.handleMouse(nil, Event(kind: MouseDownEvent, x: rectCenter(L.wordToggle).x,
                                        y: rectCenter(L.wordToggle).y), bounds)
assertEq(hitPanel.hoveredButton, 8, "word toggle hit ID")
assertEq(hitPanel.wholeWord, true, "word toggle flips option")

# Mode tabs and replace row.
hitPanel.useRegex = false
L = sidebarLayout(hitPanel, bounds)
discard hitPanel.handleMouse(nil, Event(kind: MouseDownEvent, x: rectCenter(L.wsTab).x,
                                        y: rectCenter(L.wsTab).y), bounds)
assertEq(hitPanel.mode, smWorkspace, "workspace tab switches mode")
L = sidebarLayout(hitPanel, bounds)
assertEq(L.replaceInput.w, 0, "replace input hidden in workspace layout")

discard hitPanel.handleMouse(nil, Event(kind: MouseDownEvent, x: rectCenter(L.fileTab).x,
                                        y: rectCenter(L.fileTab).y), bounds)
assertEq(hitPanel.mode, smCurrentFile, "file tab switches mode")

L = sidebarLayout(hitPanel, bounds)
discard hitPanel.handleMouse(nil, Event(kind: MouseMoveEvent, x: rectCenter(L.replaceBtn).x,
                                        y: rectCenter(L.replaceBtn).y), bounds)
assertEq(hitPanel.hoveredButton, 2, "replace button hover matches rect")
discard hitPanel.handleMouse(nil, Event(kind: MouseMoveEvent, x: rectCenter(L.replaceAllBtn).x,
                                        y: rectCenter(L.replaceAllBtn).y), bounds)
assertEq(hitPanel.hoveredButton, 3, "replace all button hover matches rect")
discard hitPanel.handleMouse(nil, Event(kind: MouseMoveEvent, x: rectCenter(L.prevBtn).x,
                                        y: rectCenter(L.prevBtn).y), bounds)
assertEq(hitPanel.hoveredButton, 0, "previous button hover matches rect")
discard hitPanel.handleMouse(nil, Event(kind: MouseMoveEvent, x: rectCenter(L.nextBtn).x,
                                        y: rectCenter(L.nextBtn).y), bounds)
assertEq(hitPanel.hoveredButton, 1, "next button hover matches rect")

# Current-file results track hover like workspace results.
hitPanel.matches = @[FileMatch(a: 0, b: 5)]
hitPanel.mode = smCurrentFile
L = sidebarLayout(hitPanel, bounds)
discard hitPanel.handleMouse(nil, Event(kind: MouseMoveEvent, x: L.results.x + 30,
                                        y: L.results.y + 5), bounds)
assertEq(hitPanel.hoveredResult, 0, "current file result row hover is tracked")

let narrowLayout = computeLayout(1200, 800, true, false, 0, 120)
assertEq(narrowLayout.sidebar.w, MinSidebarWidth, "sidebar layout enforces minimum width")
assertEq(SidebarWidth >= MinSidebarWidth, true, "default sidebar width meets minimum")
let minSidebarL = sidebarLayout(hitPanel, rect(0, 0, MinSidebarWidth, 500))
assertEq(minSidebarL.replaceAllBtn.x + minSidebarL.replaceAllBtn.w < MinSidebarWidth,
         true, "replace all button stays inside minimum sidebar width")

# --- UTF-8 rune-aware cursor movement, backspace, and clamped insertion ---
proc makeTextEvent(s: string): Event =
  result = Event(kind: TextInputEvent)
  for i in 0 ..< 4:
    result.text[i] = if i < s.len: s[i] else: '\0'

var utfPanel = newSearchPanel(Font(0), FontMetrics())
utfPanel.isVisible = true
utfPanel.focus = 0
utfPanel.findText = "αβγ"  # 6 bytes, 2 bytes per rune
utfPanel.findCursor = utfPanel.findText.len
discard utfPanel.handleInput(nil, Event(kind: KeyDownEvent, key: KeyBackspace))
assertEq(utfPanel.findText, "αβ", "backspace removes whole multi-byte rune")
assertEq(utfPanel.findCursor, 4, "cursor after backspace on rune boundary")
discard utfPanel.handleInput(nil, Event(kind: KeyDownEvent, key: KeyLeft))
assertEq(utfPanel.findCursor, 2, "left moves by one rune")
discard utfPanel.handleInput(nil, makeTextEvent("X"))
assertEq(utfPanel.findText, "αXβ", "insert at cursor position")
assertEq(utfPanel.findCursor, 3, "cursor advances past inserted byte length")
utfPanel.findCursor = 999
discard utfPanel.handleInput(nil, makeTextEvent("Z"))
assertEq(utfPanel.findText, "αXβZ", "out-of-range cursor clamped to text end on insert")
discard utfPanel.handleInput(nil, Event(kind: KeyDownEvent, key: KeyRight))
assertEq(utfPanel.findCursor, utfPanel.findText.len, "right cursor clamped to text length")

# --- Paste inserts at cursor on a single line without polluting history ---
var savedCbText = ""
clipboardRelays = ClipboardRelays(
  getText: proc (): string = savedCbText,
  putText: proc (s: string) = discard)
utfPanel.findText = "ab"
utfPanel.findCursor = 1
utfPanel.searchHistory = @[]
savedCbText = "X\nY"
let pasteMod = when defined(macosx): GuiPressed else: CtrlPressed
discard utfPanel.handleInput(nil, Event(kind: KeyDownEvent, key: KeyV, mods: {pasteMod}))
assertEq(utfPanel.findText, "aXYb", "paste inserts single-line text at cursor")
assertEq(utfPanel.findCursor, 3, "paste advances cursor by inserted length")

# Typing text input must not push every keystroke into history.
utfPanel.searchHistory = @[]
utfPanel.findText = ""
utfPanel.findCursor = 0
for ch in ["n", "ne", "nee"]:
  discard utfPanel.handleInput(nil, makeTextEvent(ch))
assertEq(utfPanel.searchHistory.len, 0, "typing does not push intermediate prefixes to history")

# --- Alt+C shortcut swallows the Cocoa dead-key text event (ç) ---
var altPanel = newSearchPanel(Font(0), FontMetrics())
altPanel.isVisible = true
altPanel.focus = 0
altPanel.findText = "abc"
altPanel.findCursor = 3
discard altPanel.handleInput(nil, Event(kind: KeyDownEvent, key: KeyC, mods: {AltPressed}))
assertEq(altPanel.caseSensitive, true, "alt-C toggles case option")
let cedBefore = altPanel.findText
discard altPanel.handleInput(nil, makeTextEvent("\xc3\xa7"))
assertEq(altPanel.findText, cedBefore, "following ç text input from Alt+C is swallowed")
discard altPanel.handleInput(nil, makeTextEvent("d"))
assertEq(altPanel.findText, cedBefore & "d", "next normal character after Alt shortcut is not swallowed")

# --- Workspace search debounces keystrokes and separates status from error text ---
let wsTmp = getTempDir() / "drift_ws_debounce_test"
if dirExists(wsTmp): removeDir(wsTmp)
createDir(wsTmp)
writeFile(wsTmp / "a.txt", "needle one\nneedle two\n")

var wsPanel = newSearchPanel(Font(0), FontMetrics())
wsPanel.isVisible = true
wsPanel.mode = smWorkspace
wsPanel.workspaceRoot = wsTmp
wsPanel.focus = 0
for ch in ["n", "e", "e"]:
  discard wsPanel.handleInput(nil, makeTextEvent(ch))
assertEq(wsPanel.findText, "nee", "workspace typing accumulates characters")
assertEq(wsPanel.workspaceSearchPending, true, "workspace typing schedules debounced search")
assertEq(wsPanel.workspaceSearchInProgress, false, "workspace search does not start synchronously per keystroke")
wsPanel.workspaceSearchDueTick = 0
wsPanel.pollWorkspaceSearch()
var wsGuard = 0
while wsPanel.workspaceSearchInProgress and wsGuard < 10000:
  if wsPanel.statusText == "Searching...":
    assertEq(wsPanel.errorText, "", "searching status is not stored as errorText")
  wsPanel.pollWorkspaceSearch()
  inc wsGuard
assertEq(wsPanel.workspaceSearchInProgress, false, "workspace debounced search completes")
assertEq(wsPanel.errorText, "", "completed workspace search has no error text")
assertEq(wsPanel.statusText, "", "status text cleared after completion")
assertEq(wsPanel.workspaceMatches.len, 2, "debounced workspace search finds matches in file")
removeDir(wsTmp)

fontRelays.measureText = proc (f: Font; text: string): TextExtent {.nimcall.} =
  TextExtent(w: text.runeLen * 10, h: 16)
let fitted = fitTextToWidth(Font(0), "éééé", 20)
assertEq(fitted, "éé", "fitTextToWidth fits whole runes only")
assertEq(validateUtf8(fitted), -1, "fitTextToWidth output is valid UTF-8")
assertEq(fitTextToWidth(Font(0), "éé", 20), "éé", "fitTextToWidth short-circuits when text already fits")
assertEq(fitTextToWidth(Font(0), "éé", 5), "", "fitTextToWidth returns empty when narrower than one rune")

echo "All search panel tests passed!"
