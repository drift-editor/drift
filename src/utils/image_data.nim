## Project-local image decoding and rendering.
##
## Upstream uirelays does not provide file image relays on Linux (X11/GTK4),
## so decode images with pixie and hand finished premultiplied ARGB pixels to
## the uirelays raw-pixel relay, which every desktop backend supports.

from pixie import readImage, PixieError
import uirelays/[coords, screen]

type
  ImageData* = ref object
    pixels*: seq[uint32]
    width*, height*: int

proc loadImageData*(path: string): ImageData =
  ## Decode an image file into premultiplied ARGB pixels. Returns nil when the
  ## file is missing, unsupported, or invalid rather than raising.
  try:
    let img = readImage(path)
    if img == nil or img.width <= 0 or img.height <= 0:
      return nil
    var pixels = newSeq[uint32](img.width * img.height)
    for i in 0 ..< pixels.len:
      let c = img.data[i]
      pixels[i] = (uint32(c.a) shl 24) or (uint32(c.r) shl 16) or
                  (uint32(c.g) shl 8) or uint32(c.b)
    ImageData(pixels: pixels, width: img.width, height: img.height)
  except PixieError:
    nil

proc drawImageData*(img: ImageData; dst: Rect): bool =
  ## Draw the whole image into `dst`, scaled by the driver when needed.
  if img == nil or img.pixels.len == 0 or img.width <= 0 or img.height <= 0 or
     dst.w <= 0 or dst.h <= 0:
    return false
  let pixels = cast[ptr UncheckedArray[uint32]](unsafeAddr img.pixels[0])
  screen.drawRGBA(pixels, img.width, img.height, dst,
                  RGBAFormat.argbPremultiplied)
