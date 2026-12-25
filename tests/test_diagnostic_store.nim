import std/[tables, strutils, sets]
import uirelays
import ../src/ui/diagnostics_panel

# --- update: replace entries for a URI ---
var store: DiagnosticStore

let e1 = DiagnosticEntry(uri: "file:///a.nim", severity: SeverityError,   message: "err",  source: "nim", line: 0, col: 0)
let e2 = DiagnosticEntry(uri: "file:///a.nim", severity: SeverityWarning, message: "warn", source: "nim", line: 1, col: 0)
let e3 = DiagnosticEntry(uri: "file:///b.nim", severity: SeverityError,   message: "err2", source: "nim", line: 5, col: 3)

# 1.1 / 1.2 — store retains entries and replaces on update
store.update("file:///a.nim", @[e1, e2])
assert store.data.hasKey("file:///a.nim"), "URI should be present after update"
assert store.data["file:///a.nim"].len == 2, "Should have 2 entries"

store.update("file:///a.nim", @[e1])
assert store.data["file:///a.nim"].len == 1, "Replace should leave 1 entry"

# 1.3 — empty entries removes the URI key
store.update("file:///a.nim", @[])
assert not store.data.hasKey("file:///a.nim"), "URI should be removed when entries is empty"

# 1.4 — errorCount across all URIs
store.update("file:///a.nim", @[e1, e2])
store.update("file:///b.nim", @[e3])
assert store.errorCount() == 2, "Expected 2 errors, got " & $store.errorCount()

# 1.5 — warningCount across all URIs
assert store.warningCount() == 1, "Expected 1 warning, got " & $store.warningCount()

store.update("file:///c.nim", @[
  DiagnosticEntry(uri: "file:///c.nim", severity: SeverityInfo, message: "info"),
  DiagnosticEntry(uri: "file:///c.nim", severity: SeverityHint, message: "hint")
])
assert store.severityCounts() == (errors: 2, warnings: 1, infos: 1, hints: 1)

# Zero counts when store is empty
var empty: DiagnosticStore
assert empty.errorCount() == 0
assert empty.warningCount() == 0
assert empty.severityCounts() == (errors: 0, warnings: 0, infos: 0, hints: 0)

# --- panel mouse buttons, hit testing, and agent prompt formatting ---
let panel = newDiagnosticsPanel()
let uriA = "file:///tmp/a%20file.nim"
let uriZ = "file:///z.nim"
let m1 = DiagnosticEntry(uri: uriA, severity: SeverityError, message: "err", source: "nim", line: 0, col: 0)
let m2 = DiagnosticEntry(uri: uriA, severity: SeverityWarning, message: "warn", source: "nim", line: 1, col: 0)
let m3 = DiagnosticEntry(uri: uriZ, severity: SeverityError, message: "err2", source: "nim", line: 5, col: 3)
panel.update(uriA, @[m2, m1])
panel.update(uriZ, @[m3])
let bounds = rect(0, 0, 400, 300)
# Row 0 is group header (0..26), rows 1 and 2 are sorted entries e1 then e2.
let selected = panel.entryAt(20, DpGroupHeight + 4, bounds)
assert selected.found and selected.entry.message == "err"
let groupRow = panel.entryAt(20, 4, bounds)
assert not groupRow.found
let all = panel.allEntries()
assert all.len == 3
assert all[0].message == "err" and all[1].message == "warn" and all[2].message == "err2"

var navigations = 0
panel.onNavigate = proc(uri: string; line, col: int) = inc navigations
assert not panel.handleMouse(Event(kind: MouseDownEvent, x: 20,
  y: DpGroupHeight + 4, button: RightButton), bounds)
assert navigations == 0, "right-click must not navigate"
assert not panel.handleMouse(Event(kind: MouseDownEvent, x: 20, y: 4,
  button: RightButton), bounds)
assert uriA notin panel.collapsedGroups, "right-click on group must not collapse"
assert panel.handleMouse(Event(kind: MouseDownEvent, x: 20,
  y: DpGroupHeight + 4, button: LeftButton), bounds)
assert navigations == 1, "left-click on entry navigates"

let prompt = formatDiagnosticsPrompt(@[selected.entry])
assert "/tmp/a file.nim:1:1" in prompt
assert "(error): err" in prompt
let multiPrompt = formatDiagnosticsPrompt(all)
assert "3 problems" in multiPrompt
assert "warn" in multiPrompt and "err2" in multiPrompt

echo "All DiagnosticStore tests passed."
