## End-to-end tests for the terminex-backed VTermView widget: persistent shell,
## pipes/env persistence, Ctrl+C interrupt, ANSI colors, wide chars, local
## selection copy, wheel scrollback indicator, and vim alt-screen editing.
## Runs a real PTY session via terminex and injects uirelays Event values.

import uirelays/[screen, coords, input]
import std/[os, strutils, unicode]
import terminex
import ../src/widgets/vterm

var clipboard = ""
var drawnTexts: seq[string] = @[]

fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
    Font(1),
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 12, descent: 4, lineHeight: 16),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * 8, h: 16),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: Color): TextExtent =
    drawnTexts.add text
    TextExtent(w: text.len * 8, h: 16))

drawRelays = DrawRelays(
  fillRect: proc (r: Rect; color: Color) = discard,
  drawLine: proc (x1, y1, x2, y2: int; color: Color) = discard,
  drawPoint: proc (x, y: int; color: Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: Rect) = discard)

clipboardRelays = ClipboardRelays(
  getText: proc (): string = clipboard,
  putText: proc (text: string) = clipboard = text)

var m: FontMetrics
let font = openFont("", 16, m)

var failures = 0
proc check(msg: string; cond: bool) =
  if cond:
    echo "  PASS  ", msg
  else:
    echo "  FAIL  ", msg
    inc failures

let workDir = getTempDir() / ("drift_vterm_test_" & $getCurrentProcessId())
createDir(workDir)
let editPath = workDir / "edited.txt"
let area = rect(0, 0, 800, 400)

proc pump(v: var VTermView; ms: int) =
  let steps = max(1, ms div 5)
  for i in 0 ..< steps:
    discard v.poll()
    os.sleep(5)

proc linesOf(v: var VTermView): seq[string] =
  let info = v.session.screenInfo()
  for i in 0 ..< info.totalLineCount:
    let ln = v.session.lineAtAbsolute(i)
    var s = ""
    for c in ln:
      if not c.continuation: s.add c.text
    result.add s

proc screenText(v: var VTermView): string =
  linesOf(v).join("\n")

proc sendText(v: var VTermView; s: string) =
  for r in s.runes:
    var arr: array[4, char] = ['\0', '\0', '\0', '\0']
    let str = $r
    for i in 0 ..< min(4, str.len): arr[i] = str[i]
    discard v.handleInput(Event(kind: TextInputEvent, text: arr), area, true)

proc sendKey(v: var VTermView; k: KeyCode; mods: set[Modifier] = {}) =
  discard v.handleInput(Event(kind: KeyDownEvent, key: k, mods: mods), area, true)

proc runLine(v: var VTermView; cmd: string) =
  sendText(v, cmd)
  sendKey(v, KeyEnter)
  pump(v, 400)

proc outputAfterEcho(v: var VTermView; cmd: string): string =
  let ls = linesOf(v)
  var idx = -1
  for i, l in ls:
    if cmd in l: idx = i
  if idx < 0: return ""
  for i in idx + 1 ..< ls.len:
    result.add ls[i] & "\n"

var v = createVTermView(font)
discard v.handleInput(Event(kind: MouseMoveEvent), area, true)  # does not spawn
v.render(area, focused = true, cwd = workDir)
check("session spawned on render", v.isRunning())
pump(v, 800)
sendText(v, "pwd")
sendKey(v, KeyEnter)
pump(v, 500)
check("shell starts in given project working directory",
      workDir.extractFilename() in outputAfterEcho(v, "pwd"))

# 1. Persistent shell state, env vars, and pipelines work.
runLine(v, "export VTERM_NUM=40")
runLine(v, "cd " & workDir)
runLine(v, "echo VTERM_RES_$((VTERM_NUM+2))")
check("env var persists in shell session",
      "VTERM_RES_42" in outputAfterEcho(v, "echo VTERM_RES_"))
runLine(v, "pwd")
check("cd persists in shell session",
      workDir.extractFilename() in outputAfterEcho(v, "pwd"))

runLine(v, "printf 'a\\nb\\nc\\n' | wc -l")
let pipeOut = outputAfterEcho(v, "printf 'a")
var pipeSaw3 = false
for l in pipeOut.splitLines():
  if l.strip() == "3": pipeSaw3 = true
check("pipeline and shell quoting work", pipeSaw3)

# 2. Ctrl+C interrupts the running foreground job, shell stays alive.
runLine(v, "sleep 15")
sendKey(v, KeyC, {CtrlPressed})
pump(v, 500)
runLine(v, "echo AFTER_INT_OK")
check("Ctrl+C interrupts foreground process and shell survives",
      "AFTER_INT_OK" in outputAfterEcho(v, "echo AFTER_INT_OK") and v.isRunning())

# 3. ANSI color parsed into cell styles.
runLine(v, "printf '\\e[31mREDWORD\\e[0m\\n'")
var sawRed = false
let infoCol = v.session.screenInfo()
for r in 0 ..< infoCol.rows:
  var rowTxt = ""
  for c in 0 ..< infoCol.columns:
    rowTxt.add v.session.screen.cellAt(r, c).text
  if "REDWORD" in rowTxt:
    for c in 0 ..< infoCol.columns:
      let cell = v.session.screen.cellAt(r, c)
      if cell.text == "R" and cell.style.foreground.kind == tckIndexed and
         cell.style.foreground.index == 1:
        sawRed = true
check("SGR red mapped to cell foreground index 1", sawRed)

# 4. Wide CJK characters flow through TextInputEvent and grid.
sendText(v, "echo 中文测试")
sendKey(v, KeyEnter)
pump(v, 500)
check("UTF-8 wide characters render into grid", "中文测试" in outputAfterEcho(v, "echo 中文"))

# 5. Local mouse selection and copy.
var targetRow = -1
var targetCol = 0
for r in 0 ..< infoCol.rows:
  var rowTxt = ""
  for c in 0 ..< infoCol.columns:
    rowTxt.add v.session.screen.cellAt(r, c).text
  let pos = rowTxt.find("REDWORD")
  if pos >= 0:
    targetRow = r
    targetCol = pos
if targetRow >= 0:
  let x0 = area.x + 4 + targetCol * 8
  let y0 = area.y + 3 + targetRow * 16
  discard v.handleInput(Event(kind: MouseDownEvent, button: LeftButton, x: x0, y: y0), area, true)
  discard v.handleInput(Event(kind: MouseMoveEvent, x: x0 + 7 * 8, y: y0), area, true)
  discard v.handleInput(Event(kind: MouseUpEvent, button: LeftButton, x: x0 + 7 * 8, y: y0), area, true)
  check("mouse drag selects screen text", v.hasSelection())
  v.copySelection()
  check("selection copy writes clipboard", clipboard.contains("REDW"))
  # copyOnSelect copies automatically on mouse-up
  clipboard = ""
  v.copyOnSelect = true
  discard v.handleInput(Event(kind: MouseDownEvent, button: LeftButton, x: x0, y: y0), area, true)
  discard v.handleInput(Event(kind: MouseMoveEvent, x: x0 + 7 * 8, y: y0), area, true)
  discard v.handleInput(Event(kind: MouseUpEvent, button: LeftButton, x: x0 + 7 * 8, y: y0), area, true)
  check("copyOnSelect copies on mouse-up without explicit action",
        clipboard.contains("REDW"))
  v.copyOnSelect = false
else:
  check("REDWORD row found for selection", false)

# Wheel scroll renders scroll indicator once output exceeds one screen.
runLine(v, "for i in {1..80}; do echo SCROLL_LINE_$i; done")
pump(v, 600)
drawnTexts.setLen(0)
discard v.handleInput(Event(kind: MouseWheelEvent, x: 100, y: 10), area, true)
v.render(area, focused = true)
let joinedDraw = drawnTexts.join("|")
check("wheel up into scrollback shows indicator", joinedDraw.contains("[scroll"))
# Return to bottom with End / typing
sendText(v, " ")
sendKey(v, KeyBackspace)
pump(v, 100)

# 6. Full-screen TUI (vim) on alternate screen with raw key input.
if fileExists("/usr/bin/vim"):
  runLine(v, "vim -u NONE -N " & editPath)
  var altOk = false
  for i in 0 ..< 60:
    pump(v, 50)
    if v.session.screenInfo().alternateScreen:
      altOk = true
      break
  check("vim enters alternate screen", altOk)
  sendText(v, "i")
  pump(v, 150)
  sendText(v, "hello from terminex")
  pump(v, 300)
  check("insert mode text drawn in grid", "hello from terminex" in screenText(v))
  sendKey(v, KeyEsc)
  pump(v, 200)
  sendText(v, ":wq")
  sendKey(v, KeyEnter)
  var backToShell = false
  for i in 0 ..< 60:
    pump(v, 50)
    if not v.session.screenInfo().alternateScreen and v.session.running():
      backToShell = true
      break
  check("vim saves, quits alt screen, shell still running", backToShell)
  check("vim wrote file content", fileExists(editPath) and
        "hello from terminex" in readFile(editPath))
else:
  check("vim binary available at /usr/bin/vim", false)

# 6b. clearTerminal resets scrollback indicator and keeps shell running.
runLine(v, "for i in {1..80}; do echo MORE_$i; done")
pump(v, 500)
discard v.handleInput(Event(kind: MouseWheelEvent, x: 100, y: 10), area, true)
v.clearTerminal()
drawnTexts.setLen(0)
v.render(area, focused = true)
check("clearTerminal clears scrollback and keeps shell alive",
      v.isRunning() and not drawnTexts.join("|").contains("[scroll"))

# 7. Two VTermView instances run independent shells without cross-talk.
let workDir2 = getTempDir() / ("drift_vterm_test2_" & $getCurrentProcessId())
createDir(workDir2)
var v2 = createVTermView(font)
let area2 = rect(0, 0, 800, 300)
v2.render(area2, focused = true, cwd = workDir2)
pump(v, 400)
pump(v2, 700)
runLine(v, "cd " & workDir)
runLine(v2, "cd " & workDir2)
runLine(v, "echo ONLY_IN_SESSION_ONE")
pump(v2, 200)
runLine(v2, "echo ONLY_IN_SESSION_TWO")
pump(v, 200)
let s1txt = screenText(v)
let s2txt = screenText(v2)
check("two concurrent PTY shells run independently",
      "ONLY_IN_SESSION_ONE" in s1txt and "ONLY_IN_SESSION_TWO" notin s1txt and
      "ONLY_IN_SESSION_TWO" in s2txt and "ONLY_IN_SESSION_ONE" notin s2txt)
v2.shutdown()
removeDir(workDir2)

v.shutdown()
check("shutdown closes session cleanly", not v.isRunning())
v.shutdown()
removeDir(workDir)

if failures > 0:
  echo $failures & " FAILURES"
  quit(1)
echo "ALL PASS"
