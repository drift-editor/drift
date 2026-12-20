## AI chat UI render / model-picker state tests.
import std/strutils
import uirelays/[screen, coords]
import ../src/ui/[ai_panel, model_select_dialog, theme]

type
  FillRec = tuple[r: Rect; c: Color]
  TextRec = tuple[f: Font; x, y: int; text: string]

var fills: seq[FillRec] = @[]
var drawn: seq[TextRec] = @[]

fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
    if FontStyle.bold in style: Font(2) else: Font(1),
  openFontFace: nil,
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 12, descent: 4, lineHeight: 16),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * 8, h: 16),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: Color): TextExtent =
    drawn.add((f, x, y, text))
    TextExtent(w: text.len * 8, h: 16))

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
let font = openFont("", 13, m)

proc sameRect(a, b: Rect): bool =
  a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h

# --- header uses bold title and fits a truncated subtitle ------------------
block:
  let panel = newAIPanel("Ask AI...")
  panel.subtitle = "Built-in — DeepSeek / deepseek-v4-flash"
  const Bounds = rect(0, 0, 280, 400)
  panel.render(font, Bounds)
  var titleRec, subtitleRec: TextRec
  var foundTitle = false
  var foundSubtitle = false
  for rec in drawn:
    if rec.text == "AI Chat":
      titleRec = rec
      foundTitle = true
    elif rec.y == 8 and rec.text.len > 0 and rec.x > 12 and
         rec.text != "AI Chat":
      subtitleRec = rec
      foundSubtitle = true
  check(foundTitle, "header title is drawn")
  check(titleRec.f == Font(2), "header title uses the bold font")
  check(foundSubtitle, "header subtitle is drawn instead of being dropped")
  check(subtitleRec.text.endsWith("…"), "long subtitle is truncated with ellipsis")
  check(subtitleRec.x + subtitleRec.text.len * 8 <= 280 - 28 - 8 - 8,
        "subtitle ends before the header agent button")

# --- input area and inset field have different backgrounds ----------------
block:
  fills.setLen 0
  let panel = newAIPanel("Ask AI...")
  const Bounds = rect(0, 0, 280, 400)
  panel.render(font, Bounds)
  let surface = currentTheme.getColor(tcSurface)
  let background = currentTheme.getColor(tcBackground)
  var areaOk = false
  var fieldOk = false
  let areaRect = rect(0, 400 - 96, 280, 96)
  let fieldRect = rect(8, 400 - 96 + 24 + 6, 280 - 16, 96 - 24 - 12)
  for fill in fills:
    if sameRect(fill.r, areaRect) and fill.c == surface: areaOk = true
    if sameRect(fill.r, fieldRect) and fill.c == background: fieldOk = true
  check(areaOk, "input area uses the panel surface color")
  check(fieldOk, "inset input field uses the background color")

# --- model picker opens on the active model/preset -------------------------
block:
  var dlg = newModelSelectDialog(font)
  dlg.lightProvider = "deepseek"
  dlg.lightModel = "deepseek-v4-flash"
  dlg.heavyProvider = "deepseek"
  dlg.heavyModel = "deepseek-v4-pro"
  var models: seq[tuple[providerId, model, label: string]] = @[
    ("deepseek", "deepseek-v4-flash", "DeepSeek V4 Flash"),
    ("deepseek", "deepseek-v4-pro", "DeepSeek V4 Pro"),
    ("openai", "gpt-4.1", "GPT-4.1")
  ]
  dlg.setModels(models)
  dlg.show("auto", "deepseek", "deepseek-v4-flash")
  check(dlg.selectedIndex == 0, "auto preset selects the Auto item")
  dlg.show("lightweight", "deepseek", "deepseek-v4-flash")
  check(dlg.selectedIndex == 1, "lightweight preset selects the light model")
  dlg.show("heavyweight", "deepseek", "deepseek-v4-pro")
  check(dlg.selectedIndex == 2, "heavyweight preset selects the heavy model")

  # Selecting a model below the fold scrolls the list to keep it visible.
  var many: seq[tuple[providerId, model, label: string]] = @[]
  for i in 0 ..< 20:
    many.add(("p", "m" & $i, "Model " & $i))
  dlg.setModels(many)
  dlg.show("heavyweight", "p", "m18")
  check(dlg.selectedIndex == 19, "model at index 18 + Auto item is selected")
  check(dlg.scrollOffset > 0, "list scrolls to show the selected model")

echo "All AI UI tests passed!"
