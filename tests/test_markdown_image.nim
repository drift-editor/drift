## Markdown image lines render decoded pixels through drawRGBA without
## relying on uirelays file image relays.
import std/os
from pixie import newImage, rgbx, writeFile
import uirelays/[coords, screen]
import ../src/widgets/synedit

var failures = 0
proc check(name: string; cond: bool) =
  if cond:
    echo "  PASS  ", name
  else:
    inc failures
    echo "  FAIL  ", name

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

var drawCalls = 0
var lastFormat = RGBAFormat.rgbOpaque
var placeholderSeen = false
drawRelays = DrawRelays(
  fillRect: proc (r: Rect; color: Color) =
    if color == color(52, 56, 64):
      placeholderSeen = true,
  drawLine: proc (x1, y1, x2, y2: int; color: Color) = discard,
  drawPoint: proc (x, y: int; color: Color) = discard,
  drawRGBA: proc (pixels: ptr UncheckedArray[uint32]; w, h: int;
                  dst: Rect; format: RGBAFormat): bool =
    inc drawCalls
    lastFormat = format
    true)

let pngPath = getTempDir() / "drift_test_markdown_image.png"
let img = newImage(8, 4)
for i in 0 ..< img.data.len:
  img.data[i] = rgbx(40, 80, 120, 255)
writeFile(img, pngPath)

var ed = createSynEdit(Font(1))
ed.lang = langMarkdown
ed.flags = {rfMarkdownImages}
ed.setText("![pic](" & pngPath & ")\n")
drawCalls = 0
placeholderSeen = false
ed.render(rect(0, 0, 400, 200), showCursor = false)
check("markdown image draws through drawRGBA", drawCalls == 1)
check("markdown image uses premultiplied ARGB",
      lastFormat == RGBAFormat.argbPremultiplied)
check("decoded markdown image shows no placeholder", not placeholderSeen)

ed.setText("![pic](" & pngPath & ".missing)\n")
drawCalls = 0
placeholderSeen = false
ed.render(rect(0, 0, 400, 200), showCursor = false)
check("missing markdown image keeps placeholder",
      drawCalls == 0 and placeholderSeen)

if fileExists(pngPath): removeFile(pngPath)
if failures > 0:
  quit(1)
echo "All markdown image tests passed!"
