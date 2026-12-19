## Double-click selection: the caret goes after the word, and highlighting part
## of a syntax token must not split its shaping and shift the text after it.
import uirelays/[screen, coords, input]
import ../src/widgets/[synedit, theme]

type
  DrawRec = tuple[x, y: int, text: string]
  FillRec = tuple[r: Rect; color: Color]

var drawn: seq[DrawRec] = @[]
var fills: seq[FillRec] = @[]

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
                  fg, bg: Color): TextExtent =
    if text.len > 0: drawn.add((x, y, text))
    TextExtent(w: text.len * 8, h: LineH))
drawRelays = DrawRelays(
  fillRect: proc (r: Rect; color: Color) = fills.add((r, color)),
  drawLine: proc (x1, y1, x2, y2: int; color: Color) = discard,
  drawPoint: proc (x, y: int; color: Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: Rect) = discard)

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var m: FontMetrics
let font = openFont("", 16, m)
const Area = rect(0, 0, 400, 160)

proc findText(s: string): DrawRec =
  for d in drawn:
    if d.text == s: return d
  echo "FAIL: missing text run ", s
  quit(1)

proc doubleClick(ed: var SynEdit; x, y: int) =
  discard ed.draw(Event(kind: MouseDownEvent, x: x, y: y,
                        clicks: 1, button: LeftButton), Area, focused = true)
  drawn.setLen 0
  fills.setLen 0
  discard ed.draw(Event(kind: MouseDownEvent, x: x, y: y,
                        clicks: 2, button: LeftButton), Area, focused = true)

block:
  var ed = createSynEdit(font)
  const text = "let foo = 1"
  ed.setText(text)
  drawn.setLen 0
  discard ed.draw(Event(kind: NoEvent), Area, focused = true)
  let foo = findText("foo")
  let clickX = foo.x + 4
  let clickY = foo.y + LineH div 2
  drawn.setLen 0
  fills.setLen 0
  doubleClick(ed, clickX, clickY)
  check(ed.getSelectedText() == "foo", "double-click selects identifier")
  check(ed.cursor == "let foo".len,
        "caret is after the identifier, got " & $ed.cursor)
  check(ed.cursorRect.x == foo.x + "foo".len * 8,
        "identifier caret rect is at the word end, got " & $ed.cursorRect.x)
  check(findText("foo").x == foo.x, "identifier does not move")

block:
  var ed = createSynEdit(font)
  const text = "let s = \"foo bar\""
  ed.setText(text)
  drawn.setLen 0
  discard ed.draw(Event(kind: NoEvent), Area, focused = true)
  let token = findText("\"foo bar\"")
  let clickX = token.x + 8 + 12
  let clickY = token.y + LineH div 2
  drawn.setLen 0
  fills.setLen 0
  doubleClick(ed, clickX, clickY)
  check(ed.getSelectedText() == "foo", "double-click selects word inside string")
  check(ed.cursor == "let s = \"foo".len,
        "caret is after the selected word, got " & $ed.cursor)
  check(ed.cursorRect.x == token.x + "\"foo".len * 8,
        "string caret rect is at the word end, got " & $ed.cursorRect.x)
  # The string is still one shaped run at its original position; only the
  # background is painted in selected/unselected spans.
  var tailRuns: seq[DrawRec] = @[]
  for d in drawn:
    if d.y == token.y and d.x >= token.x: tailRuns.add d
  check(tailRuns.len == 1 and tailRuns[0] == token,
        "the string token is drawn whole at its old x: " & $tailRuns)
  var selFill = rect(0, 0, 0, 0)
  for f in fills:
    if f.color == ed.theme.selBg: selFill = f.r
  check(selFill.x == token.x + 8 and selFill.w == "foo".len * 8,
        "selection background covers the word, got " & $selFill)

proc clickAt(ed: var SynEdit; x, y: int; shift = false) =
  let mods: set[Modifier] = if shift: {ShiftPressed} else: {}
  discard ed.draw(Event(kind: MouseDownEvent, x: x, y: y, mods: mods,
                        clicks: 1, button: LeftButton), Area, focused = true)
  discard ed.draw(Event(kind: MouseUpEvent, x: x, y: y, mods: mods,
                        button: LeftButton), Area, focused = true)

block:
  var ed = createSynEdit(font)
  const text = "alpha beta\ngamma delta"
  ed.setText(text)
  drawn.setLen 0
  discard ed.draw(Event(kind: NoEvent), Area, focused = true)
  let alpha = findText("alpha")
  let beta = findText("beta")
  let delta = findText("delta")
  let y0 = alpha.y + LineH div 2
  let y1 = findText("gamma").y + LineH div 2

  # Plain click then shift-click selects the range between the two carets.
  clickAt(ed, alpha.x + 1, y0)
  check(ed.cursor == 0, "plain click puts the caret at offset 0, got " & $ed.cursor)
  clickAt(ed, beta.x + 8 * 2 + 1, y0, shift = true)
  check(ed.getSelectedText() == "alpha be",
        "shift-click selects forward range, got " & ed.getSelectedText())

  # A further shift-click keeps the original anchor.
  clickAt(ed, beta.x + 8 * 4 + 1, y0, shift = true)
  check(ed.getSelectedText() == "alpha beta",
        "second shift-click extends from the same anchor, got " &
        ed.getSelectedText())

  # Plain click on a later line, then shift-click backwards across lines.
  clickAt(ed, delta.x + 1, y1)
  check(not ed.hasSelection(), "plain click clears the old selection")
  clickAt(ed, alpha.x + 8 * 2 + 1, y0, shift = true)
  check(ed.getSelectedText() == "pha beta\ngamma ",
        "shift-click selects backwards across lines, got " &
        ed.getSelectedText())

  # Shift-click after a keyboard-made selection also extends from the anchor.
  ed.setText(text)
  ed.gotoPos(0)
  discard ed.handleInput(Event(kind: KeyDownEvent, key: KeyRight,
                               mods: {ShiftPressed}), Area, focused = true)
  drawn.setLen 0
  discard ed.draw(Event(kind: NoEvent), Area, focused = true)
  let beta2 = findText("beta")
  clickAt(ed, beta2.x + 1, beta2.y + LineH div 2, shift = true)
  check(ed.getSelectedText() == "alpha ",
        "shift-click extends a keyboard selection, got " &
        ed.getSelectedText())

echo "All synedit selection tests passed!"
