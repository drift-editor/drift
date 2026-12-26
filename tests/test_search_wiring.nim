## App-level wiring regression tests for search focus, root sync, and result jumps.

include ../src/app/app
import ../src/core/config as config
import uirelays/screen as uiscreen
import std/[os, strutils]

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

let tmp = getTempDir() / "drift_search_wiring_test"
if dirExists(tmp): removeDir(tmp)
createDir(tmp)

let filePath = tmp / "notes.txt"
# Line 2 has a two-byte rune before "needle": byte column of "needle" is 3.
writeFile(filePath, "first line\né needle end\nlast line\n")

var app = createApp(config.defaultConfig())
initCommands(app)
app.font = Font(1)
app.screen = asWorkspace
app.statusBar = newStatusBar()
app.gitPanel = newGitPanel()
app.diagPanel = newDiagnosticsPanel()
app.tooltip = newTooltip()
app.fileExplorer = newFileExplorer()
app.fileWatcher = newFileWatcher()
app.searchPanel = newSearchPanel(Font(1), FontMetrics(), app.config)
app.wireSearchCallbacks()
app.width = 1000
app.height = 700

# --- openFolder syncs search workspace root ---
app.openFolder(tmp)
check(app.searchPanel.workspaceRoot == tmp, "openFolder sets search workspaceRoot")
check(app.fileExplorer.rootPath == tmp, "openFolder sets explorer rootPath")

# --- Workspace search command focuses search input ---
app.showWorkspaceSearch()
check(app.focus == afSearch, "showWorkspaceSearch sets app.focus to afSearch")
check(app.searchPanel.isVisible, "workspace search visible")
check(app.searchPanel.inline == false, "workspace search uses sidebar presentation")
check(app.searchPanel.mode == smWorkspace, "workspace search sets smWorkspace mode")

# --- Workspace result click jumps to exact line and byte column ---
app.searchPanel.onWorkspaceResultClick(filePath, 1, 3)
check(app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len, "result click opened file")
let ed = addr app.buffers[app.currentBuffer].ed
check(ed.currentLine == 1, "result click lands on 0-based line 1 (line 2), got " & $ed.currentLine)
let expectedCursor = ed[].fullText().find("needle")
let actualCursor = ed[].cursor()
check(actualCursor == expectedCursor,
      "result click lands on exact byte column of needle, got " & $actualCursor & " want " & $expectedCursor)

# --- F3 next/previous commands step sidebar search from editor focus ---
app.searchPanel.mode = smCurrentFile
app.searchPanel.findText = "line"
app.searchPanel.findCursor = 4
app.searchPanel.show(addr app.buffers[app.currentBuffer].ed)
app.showSearchPanel = true
app.sidebarVisible = true
app.focus = afEditor
let beforeIdx = app.searchPanel.currentMatchIndex
app.commands.exec("search.findNext")
check(app.searchPanel.currentMatchIndex == (beforeIdx + 1) mod max(1, app.searchPanel.matches.len),
      "F3 next steps sidebar search matches while editor focused")
app.commands.exec("search.findPrevious")
check(app.searchPanel.currentMatchIndex == beforeIdx, "F3 previous steps back")

# --- CLI startup sidebar search shows panel and focuses it ---
app.searchPanel.hide(nil)
app.focus = afEditor
app.configureStartupView(false, "search", "")
check(app.searchPanel.isVisible, "configureStartupView search makes panel visible")
check(app.focus == afSearch, "configureStartupView search focuses afSearch")

removeDir(tmp)
echo "OK: test_search_wiring"
