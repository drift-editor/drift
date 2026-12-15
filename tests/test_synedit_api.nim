import uirelays/[screen, coords, input]
import ../src/widgets/[synedit, theme]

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

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var m: FontMetrics
let font = openFont("", 16, m)
const Area = rect(0, 0, 400, 160)

var ed = createSynEdit(font, defaultTheme())
ed.setText("alpha beta_2\nhello world\n")
discard ed.draw(Event(kind: NoEvent), Area, focused = true)
check(ed.padding.x > 0 and ed.padding.y > 0, "padding is exposed")
check(ed.cursorRect.h > 0, "cursor rect after render")

let w = ed.wordAt(8)
check(w.word == "beta_2" and w.a == 6 and w.b == 11, "wordAt returns identifier and range")
check(ed.wordAt(5) == ("", -1, -1), "wordAt rejects whitespace")
ed.gotoPos(12)
check(ed.getWordPrefix() == "beta_2", "getWordPrefix")
ed.replaceWordPrefix("gamma")
check(ed.getLineText(0) == "alpha gamma", "replaceWordPrefix updates text")
ed.undo()
check(ed.getLineText(0) == "alpha beta_2", "replaceWordPrefix is one undo step")

var utf = createSynEdit(font, defaultTheme())
utf.setText("\xC3\xA4bc\nxy\n")
check(utf.lineAndByteCol(2) == (1, 2), "lineAndByteCol counts bytes on line 1")
check(utf.lineAndByteCol(5) == (2, 0), "lineAndByteCol on line 2")
check(utf.lineAndByteCol(6) == (2, 1), "lineAndByteCol second byte on line 2")
utf.gotoLineBytes(1, 2)
check(utf.cursor == 2, "gotoLineBytes lands after multibyte rune")

var longEd = createSynEdit(font, defaultTheme())
var text = ""
for i in 0 ..< 100: text.add "line " & $i & "\n"
longEd.setText(text)
longEd.gotoPos(0)
discard longEd.draw(Event(kind: NoEvent), Area, focused = true)
check(longEd.span > 0, "span known after render")
longEd.scrollTo(40)
check(longEd.firstLine == 40, "scrollTo sets top line")
longEd.centerLine(50)
check(longEd.firstLine == 50 - (longEd.span - 1) div 2, "centerLine centers the row")
let before = longEd.firstLine
longEd.wheelScroll(3)
check(longEd.firstLine < before, "wheelScroll scrolls up")
longEd.gotoLine(99, 0)
longEd.revealCaret()
check(longEd.currentLine >= longEd.firstLine and
      longEd.currentLine < longEd.firstLine + longEd.span, "revealCaret brings caret into view")
check(longEd.textVersion() > 0, "textVersion available")

echo "All synedit API tests passed!"
