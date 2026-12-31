## App-level terminal session tests (F22/F23): session lifecycle, the ⋯ menu,
## copy/clear actions and the copy-on-select hook.
include ../src/app/app
import ../src/core/config as config
import uirelays/screen as uiscreen
import std/os

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var clipboard = ""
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
drawRelays = DrawRelays(
  fillRect: proc (r: coords.Rect; color: uiscreen.Color) = discard,
  drawLine: proc (x1, y1, x2, y2: int; color: uiscreen.Color) = discard,
  drawPoint: proc (x, y: int; color: uiscreen.Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: coords.Rect) = discard)
clipboardRelays = ClipboardRelays(
  getText: proc (): string = clipboard,
  putText: proc (text: string) = clipboard = text)

# Keep config writes out of the user's real config dir.
let tmp = getTempDir() / "drift_term_test"
createDir(tmp / "cfg")
putEnv("XDG_CONFIG_HOME", tmp / "cfg")

var app = createApp(config.defaultConfig())
initCommands(app)
app.font = Font(1)
app.termFont = Font(1)
app.uiFont = Font(1)
app.screen = asWorkspace
app.statusBar = newStatusBar()
app.gitPanel = newGitPanel()
app.diagPanel = newDiagnosticsPanel()
app.searchPanel = newSearchPanel(Font(0), FontMetrics(), app.config)
app.tooltip = newTooltip()
app.contextMenu = newContextMenu(Font(1))
app.sidebarVisible = false
app.aiPanelVisible = false
app.width = 1000
app.height = 700
# createApp does not run init(); set up the first session by hand.
app.terms = @[createVTermView(Font(1))]
app.activeTerm = 0
app.termNums = @[1]
app.nextTermNum = 2

# --- new session becomes active and shows the panel ---
let idx = app.newTermSession()
check(idx == 1, "new session index")
check(app.terms.len == 2, "two sessions")
check(app.activeTerm == 1, "new session active")
check(app.termNums == @[1, 2], "stable numbering")
check(app.showTerminal and app.bottomPanelTab == "terminal", "panel shown")
check(app.focus == afTerminal, "focus on terminal")

# --- switch and close ---
app.switchTermSession(0)
check(app.activeTerm == 0, "switch back")
app.closeTermSession(0)   # close active session 0; session 2 stays
check(app.terms.len == 1, "one left after close")
check(app.activeTerm == 0, "active adjusted")
check(app.termNums == @[2], "numbering kept")
check(app.showTerminal, "panel stays open while sessions remain")
app.closeTermSession(0)   # closing the last closes the panel
check(app.terms.len == 1, "one fresh background session kept")
check(app.termNums == @[1], "numbering reset for next open")
check(not app.showTerminal, "closing last session hides the panel")

# --- lazy sessions: copy/clear actions are safe before a shell is spawned ---
clipboard = "sentinel"
app.terminalCopySelection()
check(clipboard == "sentinel", "copy with no selection leaves clipboard unchanged")
app.terminalClear()
check(true, "clear on lazy unspawned session is safe")

# --- toggle persists ---
app.toggleTermCopyOnSelect()
check(app.config.terminalCopyOnSelect, "toggle on")
let saved = config.loadConfig()
check(saved.terminalCopyOnSelect, "persisted on")
app.toggleTermCopyOnSelect()
check(not config.loadConfig().terminalCopyOnSelect, "persisted off")

# --- the ⋯ menu has the expected items ---
app.showTerminalMenu(200, 500)
check(app.contextMenu.isVisible, "menu shown")
var ids: seq[string]
for it in app.contextMenu.items:
  if it.id.len > 0: ids.add it.id
check("terminal.new" in ids, "menu: new")
check("terminal.close" in ids, "menu: close")
check("terminal.copy" in ids, "menu: copy")
check("terminal.clear" in ids, "menu: clear")
check("terminal.copyOnSelect" in ids, "menu: copy-on-select")

# --- commands registered ---
check(app.commands.hasCommand("terminal.new"), "command new")
check(app.commands.hasCommand("terminal.close"), "command close")
check(app.commands.hasCommand("terminal.toggleCopyOnSelect"), "command toggle")

# --- regression: one physical click on "New Terminal" creates ONE session ---
# Simulate the real event path: ⋯ mouse-down/up, then menu-item mouse-down/up,
# rebuilding the node tree before each event like the run loop does.
app.contextMenu.hide()
app.showTerminal = true
app.bottomPanelTab = "terminal"
app.terminalHeight = 200
let layout2 = computeLayout(app.width, app.height, app.sidebarVisible,
                            app.showTerminal, app.terminalHeight,
                            app.sidebarWidth, app.aiPanelVisible,
                            app.aiPanelWidth)
let edLayout2 = app.editorLayoutFor(layout2.editor)
let hdr = layout2.termHeader
let strip1 = app.bottomTabStrip(hdr)
check(strip1.extraSessionRects.len == 0, "single session shows only the Terminal tab")
let dotsX = strip1.dotsRect.x + 10
let dotsY = hdr.y + 10
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: dotsX, y: dotsY,
  button: LeftButton, clicks: 1), layout2, edLayout2)
check(app.contextMenu.isVisible, "dots click opens menu")
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: MouseUpEvent, x: dotsX, y: dotsY,
  button: LeftButton), layout2, edLayout2)
check(app.contextMenu.isVisible, "menu stays open after dots mouse-up")
let before = app.terms.len
let itemX = app.contextMenu.bounds.x + 20
let itemY = app.contextMenu.bounds.y + 15   # first item: New Terminal
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent, x: itemX, y: itemY,
  button: LeftButton, clicks: 1), layout2, edLayout2)
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: MouseUpEvent, x: itemX, y: itemY,
  button: LeftButton), layout2, edLayout2)
check(app.terms.len == before + 1, "one click creates exactly one session")
let strip2 = app.bottomTabStrip(hdr)
check(strip2.extraSessionRects.len == 1, "one extra session tab after one new terminal")
check(strip2.debugRect == strip1.debugRect and
      strip2.extraSessionRects[0].x == strip2.debugRect.x + strip2.debugRect.w,
      "Debug stays put and extra session tab sits right after Debug")

# Clicking the Terminal tab itself selects session 0 again.
let termTabX = strip2.termRect.x + 10
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent,
  x: termTabX, y: hdr.y + 10, button: LeftButton, clicks: 1), layout2, edLayout2)
check(app.activeTerm == 0 and app.bottomPanelTab == "terminal",
      "clicking Terminal tab selects first session")
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: MouseUpEvent,
  x: termTabX, y: hdr.y + 10, button: LeftButton), layout2, edLayout2)

# Close the extra tab via its ×; then close the last session via ⋯ > Close Terminal.
let xExtra = strip2.extraSessionRects[0].x + BottomTabWidth - 4
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent,
  x: xExtra, y: hdr.y + 10, button: LeftButton, clicks: 1), layout2, edLayout2)
check(app.terms.len == 1 and app.showTerminal, "one session left after × close")
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent,
  x: dotsX, y: dotsY, button: LeftButton, clicks: 1), layout2, edLayout2)
let closeItemY = app.contextMenu.bounds.y + 46   # second item: Close Terminal
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: MouseDownEvent,
  x: dotsX + 20, y: closeItemY, button: LeftButton, clicks: 1), layout2, edLayout2)
check(not app.showTerminal and app.terms.len == 1,
      "closing the last session closes the terminal panel")

# Unified PTY sessions in the original Terminal tabs: default tab is "terminal",
# extra PTY sessions reuse extraSessionRects, Ctrl+Alt+T adds one from editor.
let freshApp = createApp(config.defaultConfig())
check(freshApp.bottomPanelTab == "terminal",
      "default bottomPanelTab is the original Terminal tab")
app.showTerminal = true
app.bottomPanelTab = "terminal"
app.focus = afEditor
let beforePty = app.terms.len
app.rootNode = buildNodeTree(app, layout2)
discard app.dispatchInputEvent(Event(kind: KeyDownEvent, key: KeyT,
  mods: {CtrlPressed, AltPressed}), layout2, edLayout2)
check(app.terms.len == beforePty + 1 and app.activeTerm == app.terms.len - 1 and
      app.bottomPanelTab == "terminal" and app.showTerminal,
      "Ctrl+Alt+T creates a PTY session in the existing Terminal tabs")
app.switchTermSession(0)
check(app.activeTerm == 0 and app.bottomPanelTab == "terminal",
      "clicking/switching session 0 selects the Terminal tab")

# Project directory propagation: termInitialCwd follows fileExplorer rootPath.
let projDir = getTempDir() / ("drift_proj_cwd_" & $getCurrentProcessId())
createDir(projDir)
app.fileExplorer = newFileExplorer()
app.fileExplorer.setRootPath(projDir)
check(app.termInitialCwd() == projDir, "termInitialCwd uses project rootPath")
app.closeTermSession(app.activeTerm)
removeDir(projDir)

for i in 0 ..< app.terms.len: app.terms[i].shutdown()
echo "ALL PASS"