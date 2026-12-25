## Composer layout scaling and IME composition preview tests.

import uirelays/[screen, coords]
import uirelays/input
import ../src/ui/ai_panel

var drawn: seq[tuple[x, y: int; text: string]] = @[]
var measureCalls = 0
var measuredBytes = 0

proc utf8RuneCount(s: string): int =
  for c in s:
    if (ord(c) and 0xC0) != 0x80:
      inc result

fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
    Font(1),
  openFontFace: nil,
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 12, descent: 4, lineHeight: 16),
  measureText: proc (f: Font; text: string): TextExtent =
    inc measureCalls
    measuredBytes += text.len
    TextExtent(w: utf8RuneCount(text) * 8, h: 16),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: Color): TextExtent =
    drawn.add((x, y, text))
    TextExtent(w: text.len * 8, h: 16))

drawRelays = DrawRelays(
  fillRect: proc (r: Rect; color: Color) = discard,
  drawLine: proc (x1, y1, x2, y2: int; color: Color) = discard,
  drawPoint: proc (x, y: int; color: Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: Rect) = discard)

windowRelays.setClipRect = proc (r: Rect) = discard
windowRelays.restoreState = proc () = discard

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

var m: FontMetrics
let font = openFont("", 13, m)

# Long CJK input lays out with O(n) total measured bytes (no growing-prefix O(n*w) rescans).
block:
  var s = ""
  for i in 0 ..< 600:
    s.add("中")
  measureCalls = 0
  measuredBytes = 0
  let layout = layoutText(s, font, 160)
  let totalLines = layout.lines.len
  check(totalLines > 1, "CJK text wraps into multiple lines")
  check(measureCalls < 650, "each rune measured at most once: got " & $measureCalls)
  check(measuredBytes <= s.len * 3,
        "measured byte volume linear in input length, got " & $measuredBytes &
        " for input " & $s.len)

# Hard-broken CJK byte ranges stay contiguous and cover the paragraph.
block:
  let s = "这是一段没有空格的中文输入用来验证折行边界保持连续覆盖原文"
  let layout = layoutText(s, font, 56)
  check(layout.lines.len > 2, "multiple hard-broken lines produced")
  var prevEnd = 0
  for line in layout.lines:
    check(line.startByte == prevEnd, "hard-break lines share boundary")
    check(line.endByte > line.startByte, "line range non-empty")
    check(line.text == s[line.startByte ..< line.endByte], "line text matches slice")
    prevEnd = line.endByte
  check(prevEnd == s.len, "layout covers full text")

# IME composition preview is shown at caret without mutating inputText until commit.
block:
  var panel = newAIPanel("Ask AI...")
  panel.focused = true
  panel.inputText = "abc"
  panel.cursorPos = 1
  const Bounds = rect(0, 0, 320, 400)
  panel.render(font, Bounds)

  panel.handleComposition("ni")
  check(panel.inputText == "abc", "composition preview does not touch committed text")
  check(panel.compositionText == "ni", "composition string stored")

  drawn.setLen(0)
  panel.render(font, Bounds)
  var previewDrawn = false
  for rec in drawn:
    if rec.text == "ni": previewDrawn = true
  check(previewDrawn, "composition preview text rendered")

  # Commit via TextInput replaces selection/inserts at caret and clears preview.
  var e: Event
  e.kind = TextInputEvent
  e.text = [char(0xE4), char(0xBD), char(0xA0), '\0']
  check(panel.handleTextInput(e), "committed TextInput handled")
  check(panel.inputText == "a你bc", "committed text inserted at caret")
  check(panel.compositionText.len == 0, "composition preview cleared after commit")

  # Esc clears composition without needing to close twice when blurring.
  panel.handleComposition("test")
  discard panel.handleKey(Event(kind: KeyDownEvent, key: KeyEsc, mods: {}))
  check(panel.compositionText.len == 0, "Esc clears composition preview")

echo "All AI input latency/composition tests passed!"
