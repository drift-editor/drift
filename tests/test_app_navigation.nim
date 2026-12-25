## App-level navigation history tests (#39): recording hooks, back/forward
## restore (cursor + viewport), forward truncation, polling and closed buffers.
include ../src/app/app
import ../src/core/config as config
import uirelays/screen as uiscreen
import std/os

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var app = createApp(config.defaultConfig())
initCommands(app)
app.navHistory = newNavigationHistory()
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
app.font = Font(1)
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

let tmp = getTempDir() / "drift_nav_test"
createDir(tmp)
let pathA = tmp / "a.txt"
let pathB = tmp / "b.txt"
var lines: string
for i in 1..40:
  lines.add("line " & $i & "\n")
writeFile(pathA, lines)
writeFile(pathB, lines)

# --- open + jump lands as one entry (provisional merge) ---
let idxA = app.openBuffer(pathA)
check(idxA >= 0, "open a")
app.gotoLineNav(idxA, 21, 0)
check(app.navHistory.len == 1, "open+goto is one entry, got " & $app.navHistory.len)
check(app.navHistory.current().get().line == 20, "arrival line 0-based")
app.pollNavigationHistory()

# --- cross-file jump records departure and arrival ---
let idxB = app.openBuffer(pathB)
check(idxB >= 0, "open b")
app.gotoLineNav(idxB, 31, 0)
app.pollNavigationHistory()
check(app.navHistory.len == 2, "two entries after cross-file jump, got " & $app.navHistory.len)
check(app.navHistory.canBack, "can back")
check(not app.navHistory.canForward, "cannot forward at tip")

# --- back restores file, cursor and viewport ---
let firstLineB = app.buffers[app.currentBuffer].ed.firstLine.int
app.navGoBack()
check(app.buffers[app.currentBuffer].path == pathA, "back returns to a")
check(app.buffers[app.currentBuffer].ed.currentLine == 20, "back restores cursor")
check(app.buffers[app.currentBuffer].ed.firstLine.int == 5, "back restores viewport")
check(app.navHistory.canForward, "can forward after back")

# --- forward returns to b ---
app.navGoForward()
check(app.buffers[app.currentBuffer].path == pathB, "forward returns to b")
check(app.buffers[app.currentBuffer].ed.currentLine == 30, "forward restores cursor")
check(app.buffers[app.currentBuffer].ed.firstLine.int == firstLineB, "forward restores viewport")

# --- new jump after back truncates forward ---
app.navGoBack()
let idxA2 = app.openBuffer(pathA)
check(idxA2 >= 0, "reopen a")
app.gotoLineNav(idxA2, 10, 0)
check(not app.navHistory.canForward, "forward truncated by new navigation")

# --- polling records large manual moves ---
app.pollNavigationHistory()
let before = app.navHistory.len
app.buffers[app.currentBuffer].ed.gotoLine(36, 0)
app.pollNavigationHistory()
check(app.navHistory.len == before + 1, "poll records large move")
app.buffers[app.currentBuffer].ed.gotoLine(37, 0)
app.pollNavigationHistory()
check(app.navHistory.len == before + 1, "poll ignores small move")

# --- back into a closed buffer reopens it ---
discard app.openBuffer(pathB)
app.gotoLineNav(app.currentBuffer, 31, 0)
app.pollNavigationHistory()
let closedIdx = app.currentBuffer
app.closeBuffer(closedIdx)
app.navGoBack()
check(app.buffers[app.currentBuffer].path == pathB, "back reopens closed buffer")
check(app.buffers[app.currentBuffer].ed.currentLine == 30, "reopened cursor restored")

removeDir(tmp)
echo "OK: test_app_navigation"