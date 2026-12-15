## File watcher self-save and external reload must keep the editor view intact.
import std/[os, times]
include ../src/app/app
import ../src/core/config as config
import uirelays/screen as uiscreen

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

let tmpDir = getTempDir() / "drift_reload_test_" & $getTime().toUnix()
createDir(tmpDir)
let path = tmpDir / "sample.txt"
var content = ""
for i in 0 ..< 100:
  content.add("line " & $i & "\n")
writeFile(path, content)

fontRelays.getFontMetrics = proc(f: Font): FontMetrics =
  FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
fontRelays.measureText = proc(f: Font; text: string): TextExtent =
  TextExtent(w: text.len * 8, h: 16)
fontRelays.drawText = proc(f: Font; x, y: int; text: string;
                           fg, bg: uiscreen.Color): TextExtent =
  TextExtent(w: text.len * 8, h: 16)

var app = createApp(config.defaultConfig())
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

var ed = createSynEdit(app.font)
ed.setText(content)
let idx = app.addAppBuffer(Buffer(documentId: -1, ed: ed, path: path))
app.currentBuffer = idx
app.focus = afEditor
app.buffers[idx].ed.gotoLine(56, 4)
app.buffers[idx].ed.firstLine = 45
let cursorLine = app.buffers[idx].ed.currentLine
let cursorCol = app.buffers[idx].ed.currentCol
let firstLine = app.buffers[idx].ed.firstLine.int
let cacheBefore = app.buffers[idx].ed.cacheId

# Own save produces a watcher notification with identical disk/buffer content.
check(app.saveBuffer(idx, silent = true), "save succeeds")
app.handleWatchedFileModified(path)
check(app.buffers[idx].ed.currentLine == cursorLine and
      app.buffers[idx].ed.currentCol == cursorCol,
      "save + own watcher event does not move cursor")
check(app.buffers[idx].ed.firstLine.int == firstLine,
      "save + own watcher event does not reset scroll")
check(app.buffers[idx].ed.cacheId == cacheBefore,
      "own save watcher event does not call setText")

# A real external reload changes text but preserves view/cursor.
var changed = content.replace("line 50\n", "line 50 changed\n")
writeFile(path, changed)
app.handleWatchedFileModified(path)
check(app.buffers[idx].ed.fullText() == changed,
      "external change reloads buffer text")
check(app.buffers[idx].ed.currentLine == cursorLine and
      app.buffers[idx].ed.currentCol == cursorCol,
      "external reload preserves cursor line/column")
check(app.buffers[idx].ed.firstLine.int == firstLine,
      "external reload preserves scroll position")

removeDir(tmpDir)
echo "File reload tests passed!"
