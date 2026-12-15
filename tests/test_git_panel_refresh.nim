## Git panel refresh scheduling: watcher/save/focus invalidation is debounced,
## coalesced, capped, and only runs while the panel is visible.
import std/[os, osproc, times]
include ../src/app/app
import ../src/core/config as config
import uirelays/screen as uiscreen

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

let repoDir = getTempDir() / "drift_git_panel_refresh_" & $getTime().toUnix()
removeDir(repoDir)
createDir(repoDir)
discard execShellCmd("cd " & repoDir.quoteShell() & " && git init -q")
discard execShellCmd("cd " & repoDir.quoteShell() & " && git config user.email 'test@test.com'")
discard execShellCmd("cd " & repoDir.quoteShell() & " && git config user.name 'Test'")
writeFile(repoDir / "tracked.txt", "one\n")
discard execShellCmd("cd " & repoDir.quoteShell() & " && git add tracked.txt && git commit -q -m 'initial'")

var app = createApp(config.defaultConfig())
app.font = Font(1)
app.screen = asWorkspace
app.gitPanel = newGitPanel()
app.gitPanel.currentPath = repoDir
app.sidebarVisible = true
app.showGitPanel = true

# Immediate refresh clears any pending debounced refresh.
app.markGitPanelDirty(nowTick = 100)
check(app.gitPanelDirty, "mark sets dirty")
app.refreshGitPanelNow()
check(not app.gitPanelDirty and app.gitPanelRefreshDueTick == 0,
      "immediate refresh clears pending state")

# Watcher/save/focus events schedule a debounced refresh.
writeFile(repoDir / "external.txt", "change\n")
app.markGitPanelDirty(nowTick = 1000)
check(app.gitPanelDirty and app.gitPanelRefreshDueTick == 1400,
      "first mark schedules refresh after debounce window")
check(not app.maybeRefreshGitPanel(nowTick = 1399), "refresh waits for debounce")
app.markGitPanelDirty(nowTick = 1100)
check(app.gitPanelRefreshDueTick == 1500, "repeated event pushes due time")
app.markGitPanelDirty(nowTick = 2300)
check(app.gitPanelRefreshDueTick == 2500,
      "continuous events are capped by max delay")

# Hidden panel keeps dirtiness without running git commands.
app.showGitPanel = false
check(not app.maybeRefreshGitPanel(nowTick = 2500),
      "hidden panel does not refresh when due")
check(app.gitPanelDirty, "hidden panel stays dirty")
app.showGitPanel = true
check(app.maybeRefreshGitPanel(nowTick = 2500),
      "visible panel refreshes once due")
check(not app.gitPanelDirty, "refresh clears dirty state")

# Window focus marks dirty immediately (zero debounce delay).
discard app.dispatchInputEvent(Event(kind: WindowFocusGainedEvent),
                               default(AppLayout), default(EditorLayout))
check(app.gitPanelDirty, "focus gain marks git panel dirty")
check(app.gitPanelRefreshDueTick <= getTicks(),
      "focus gain schedules immediate refresh")

# Saving a buffer marks the git panel dirty.
app.refreshGitPanelNow()
fontRelays.getFontMetrics = proc(f: Font): FontMetrics =
  FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
fontRelays.measureText = proc(f: Font; text: string): TextExtent =
  TextExtent(w: text.len * 8, h: 16)
fontRelays.drawText = proc(f: Font; x, y: int; text: string;
                           fg, bg: uiscreen.Color): TextExtent =
  TextExtent(w: text.len * 8, h: 16)
let savePath = repoDir / "saved.txt"
var ed = createSynEdit(app.font)
ed.setText("saved content\n")
let idx = app.addAppBuffer(Buffer(documentId: -1, ed: ed, path: savePath))
app.currentBuffer = idx
check(app.saveBuffer(idx, silent = true), "save succeeds")
check(app.gitPanelDirty, "save marks git panel dirty")

removeDir(repoDir)
echo "Git panel refresh tests passed!"
