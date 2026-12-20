## Project-local image decoding and raw-pixel rendering.
import std/os
from pixie import newImage, rgbx, writeFile
import uirelays/[coords, screen]
import ../src/utils/image_data

var failures = 0
proc check(name: string; cond: bool; detail = "") =
  if cond:
    echo "  PASS  ", name
  else:
    inc failures
    echo "  FAIL  ", name, (if detail.len > 0: "  -- " & detail else: "")

var drawCalls = 0
var lastW, lastH: int
var lastDst: Rect
var lastFormat: RGBAFormat
var firstPixel: uint32
drawRelays = DrawRelays(
  drawRGBA: proc (pixels: ptr UncheckedArray[uint32]; w, h: int;
                  dst: Rect; format: RGBAFormat): bool =
    inc drawCalls
    lastW = w
    lastH = h
    lastDst = dst
    lastFormat = format
    firstPixel = pixels[0]
    true)

let pngPath = getTempDir() / "drift_test_image_data.png"

block:
  let img = newImage(2, 1)
  img.data[0] = rgbx(255, 64, 31, 255)
  img.data[1] = rgbx(100, 50, 25, 128)
  writeFile(img, pngPath)
  let data = loadImageData(pngPath)
  check("PNG decodes with its dimensions",
        data != nil and data.width == 2 and data.height == 1)
  if data != nil:
    let expected0 = (0xFF'u32 shl 24) or (255'u32 shl 16) or
                    (64'u32 shl 8) or 31'u32
    let expected1 = (128'u32 shl 24) or (100'u32 shl 16) or
                    (50'u32 shl 8) or 25'u32
    check("pixels are packed as premultiplied ARGB",
          data.pixels[0] == expected0 and data.pixels[1] == expected1,
          $data.pixels)
    drawCalls = 0
    let ok = drawImageData(data, rect(10, 20, 80, 40))
    check("drawRGBA relay is used", ok and drawCalls == 1)
    check("full image size is passed to the relay",
          lastW == 2 and lastH == 1)
    check("destination is forwarded", lastDst == rect(10, 20, 80, 40))
    check("premultiplied format is selected",
          lastFormat == RGBAFormat.argbPremultiplied)
    check("first pixel reaches the relay", firstPixel == expected0)

block:
  check("missing file returns nil", loadImageData(pngPath & ".missing") == nil)
  writeFile(pngPath, "not an image")
  check("invalid file returns nil", loadImageData(pngPath) == nil)
  check("nil image is not drawn", not drawImageData(nil, rect(0, 0, 10, 10)))
  let onePixel = ImageData(pixels: @[1'u32], width: 1, height: 1)
  check("empty destination is rejected",
        not drawImageData(onePixel, rect(0, 0, 0, 10)))

block:
  let svgPath = getTempDir() / "drift_test_image_data.svg"
  writeFile(svgPath, "<svg width=\"3\" height=\"2\" viewBox=\"0 0 3 2\" " &
    "xmlns=\"http://www.w3.org/2000/svg\"><rect width=\"3\" height=\"2\" " &
    "fill=\"#ff0000\"/></svg>")
  let data = loadImageData(svgPath)
  check("SVG decodes with its dimensions",
        data != nil and data.width == 3 and data.height == 2)
  if fileExists(svgPath): removeFile(svgPath)

if fileExists(pngPath): removeFile(pngPath)
if failures > 0:
  quit(1)
echo "All image data tests passed!"
