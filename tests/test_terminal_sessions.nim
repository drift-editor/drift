## Several terminals, several programs at once: each terminal owns its
## runner thread, so output never crosses over and one busy terminal does
## not block another. Also covers shutdown (kill + join + reuse) and
## clearScreen. Runs real short-lived programs through the PTY layer.
import uirelays/[screen, coords, input]
import std/[os, strutils]
import ../src/widgets/[synedit, terminal]

var clipboard = ""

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

proc check(name: string; cond: bool; detail = "") =
  if cond:
    echo "  PASS  ", name
  else:
    inc failures
    echo "  FAIL  ", name, (if detail.len > 0: "  -- " & detail else: "")

proc bufText(t: Terminal): string =
  for i in 0 ..< t.ed.len: result.add t.ed[i]

proc drain(t: var Terminal; maxMs = 5000) =
  var waited = 0
  while t.processRunning and waited < maxMs:
    discard t.update()
    os.sleep(10)
    inc waited, 10

# --- two programs at once, output stays with its own terminal ---
var t1 = createTerminal(font)
var t2 = createTerminal(font)
var cmd1 = "echo session-one"
var cmd2 = "echo session-two"
discard t1.runCommand(cmd1)
discard t2.runCommand(cmd2)
check("both start together", t1.processRunning and t2.processRunning)
drain(t1); drain(t2)
check("first finished", not t1.processRunning)
check("second finished", not t2.processRunning)
check("first got its own output", "session-one" in bufText(t1))
check("second got its own output", "session-two" in bufText(t2))
check("no crossover into first", "session-two" notin bufText(t1))
check("no crossover into second", "session-one" notin bufText(t2))

# --- a busy terminal does not block another ---
var slow = "sleep 1"
discard t1.runCommand(slow)
var fast = "echo not-blocked"
discard t2.runCommand(fast)
drain(t2)
check("fast one finishes while the other is busy",
      not t2.processRunning and t1.processRunning)
check("fast output arrived", "not-blocked" in bufText(t2))

# --- shutdown kills the running program and is reusable ---
t1.shutdown()
check("shutdown stops the program", not t1.processRunning)
t1.shutdown()   # second call must be safe
var again = "echo back-again"
discard t1.runCommand(again)
drain(t1)
check("a fresh runner works after shutdown", "back-again" in bufText(t1))
t1.shutdown()
t2.shutdown()

# --- clearScreen wipes output, keeps the prompt ---
var t3 = createTerminal(font)
var cmd3 = "echo to-be-cleared"
discard t3.runCommand(cmd3)
drain(t3)
check("output present before clear", "to-be-cleared" in bufText(t3))
t3.clearScreen()
check("output gone after clear", "to-be-cleared" notin bufText(t3))
check("prompt kept after clear", bufText(t3).endsWith(">"))
t3.shutdown()

if failures > 0:
  echo $failures & " FAILURES"
  quit(1)
echo "ALL PASS"