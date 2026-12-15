import uirelays/[screen, coords, input]
import ../src/widgets/[synedit, theme]
import ../src/editor/word_index
import ../src/ui/completion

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
const Area = rect(0, 0, 500, 300)

var ed = createSynEdit(font, defaultTheme())
ed.setText("add")
ed.gotoPos(ed.len)
discard ed.draw(Event(kind: NoEvent), Area, focused = true)

var words = WordIndex()
words.addSet WordSet(name: "test", words: @["addFloat", "add_int", "Address", "unrelated"])

var comp = initCompletion(font)
comp.theme = defaultTheme()
comp.show(words, ed)
check comp.active, "completion opens for prefix"
check comp.prefix == "add", "prefix captured"
comp.draw(words, ed, Area, focused = true)
var down = Event(kind: KeyDownEvent, key: KeyDown)
check comp.handleKey(down, ed), "down handled"
var enter = Event(kind: KeyDownEvent, key: KeyEnter)
check comp.handleKey(enter, ed), "enter handled"
check ed.fullText() == "add_int", "completion inserted selected second candidate"
check not comp.active, "completion closes after accept"
ed.undo()
check ed.fullText() == "add", "completion is one undo step"

# Typing narrows the listing to the single matching candidate.
comp.show(words, ed)
ed.insertText("F")
comp.draw(words, ed, Area, focused = true)
check comp.active, "still active after narrowing"
enter = Event(kind: KeyDownEvent, key: KeyEnter)
check comp.handleKey(enter, ed), "enter after narrowing"
check ed.fullText() == "addFloat", "narrowed listing accepted addFloat"
ed.undo()
check ed.fullText() == "addF", "undo reverts accepted completion only"
ed.undo()
check ed.fullText() == "add", "undo reverts the typed narrowing character"
comp.show(words, ed)
var esc = Event(kind: KeyDownEvent, key: KeyEsc)
check comp.handleKey(esc, ed), "esc handled"
check not comp.active, "esc dismisses"

# Host-provided rows listing.
comp.choose(@["first place", "second place"], ed)
check comp.active, "choose opens listing"
check comp.handleKey(down, ed), "choose down"
check comp.handleKey(enter, ed), "choose enter"
var picked = comp.chosen
check picked == 1, "chosen reports selected row once"
check comp.chosen == -1, "chosen clears after read"

echo "All completion tests passed!"
