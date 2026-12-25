## Icon system using VS Code Codicons (SVG -> pixie -> PNG -> uirelays Image)

import std/[os, tables, strutils]
import pixie/fileformats/svg
import uirelays
import ../utils/resources

type
  IconId* = enum
    iiNone
    iiFile
    iiFolder
    iiFolderOpened
    iiSearch
    iiGear
    iiFileMedia
    iiFileCode
    iiCheck
    iiGitBranch
    iiArrowUp
    iiArrowDown
    iiArrowLeft
    iiArrowRight
    iiWarning
    iiNewFile
    iiFolderLibrary
    iiListSelection
    iiHistory
    iiEdit
    iiExplorer
    iiClose
    iiChevronUp
    iiChevronDown
    iiChevronRight
    iiCaseSensitive
    iiAdd
    iiRemove
    iiDiscard
    iiRefresh
    iiGitCommit
    iiError
    iiSparkle
    iiPlay
    iiPlayGreen
    iiBug
    iiSend
    iiStop
    iiBook
    iiSplitHorizontal
    iiSplitVertical
    iiTerminal
    iiListTree
    iiDeviceMobile
    iiInfo
    iiHint
    iiEye
    iiEyeClosed

type
  IconBitmap = ref object
    pixels: seq[uint32]
    width, height: int

var iconImages: Table[IconId, IconBitmap]
const IconSize = 16
var iconScale: int = 1

proc setIconScale*(scale: int) =
  iconScale = max(1, scale)

proc iconFileName(id: IconId): string =
  case id
  of iiFile: "file.svg"
  of iiFolder: "folder.svg"
  of iiFolderOpened: "folder-opened.svg"
  of iiSearch: "search.svg"
  of iiGear: "gear.svg"
  of iiFileMedia: "file-media.svg"
  of iiFileCode: "file-code.svg"
  of iiCheck: "check.svg"
  of iiGitBranch: "git-branch.svg"
  of iiArrowUp: "arrow-up.svg"
  of iiArrowDown: "arrow-down.svg"
  of iiArrowLeft: "arrow-left.svg"
  of iiArrowRight: "arrow-right.svg"
  of iiWarning: "warning.svg"
  of iiNewFile: "new-file.svg"
  of iiFolderLibrary: "folder-library.svg"
  of iiListSelection: "list-selection.svg"
  of iiHistory: "history.svg"
  of iiEdit: "edit.svg"
  of iiExplorer: "explorer.svg"
  of iiClose: "close.svg"
  of iiChevronUp: "chevron-up.svg"
  of iiChevronDown: "chevron-down.svg"
  of iiChevronRight: "chevron-right.svg"
  of iiCaseSensitive: "case-sensitive.svg"
  of iiAdd: "add.svg"
  of iiRemove: "remove.svg"
  of iiDiscard: "discard.svg"
  of iiRefresh: "refresh.svg"
  of iiGitCommit: "git-commit.svg"
  of iiError: "error.svg"
  of iiSparkle: "sparkle.svg"
  of iiPlay: "play.svg"
  of iiPlayGreen: "play-green.svg"
  of iiBug: "bug.svg"
  of iiSend: "send.svg"
  of iiStop: "stop.svg"
  of iiBook: "book.svg"
  of iiSplitHorizontal: "split-horizontal.svg"
  of iiSplitVertical: "split-vertical.svg"
  of iiTerminal: "terminal.svg"
  of iiListTree: "list-tree.svg"
  of iiDeviceMobile: "device-mobile.svg"
  of iiInfo: "info.svg"
  of iiHint: "lightbulb.svg"
  of iiEye: "eye.svg"
  of iiEyeClosed: "eye-closed.svg"
  of iiNone: ""

proc loadIcons*() =
  let baseDir = resourceDir() / "icons" / "codicons"

  for id in IconId.low..IconId.high:
    if id == iiNone: continue
    var svgPath = baseDir / iconFileName(id)
    if not fileExists(svgPath):
      svgPath = baseDir.parentDir / iconFileName(id)
    if not fileExists(svgPath):
      echo "[icons] missing: ", svgPath
      continue
    try:
      var svgData = readFile(svgPath)
      svgData = svgData.replace("fill=\"currentColor\"", "fill=\"#DCDCDC\"")
      let scaledSize = IconSize * iconScale
      let svg = parseSvg(svgData, scaledSize, scaledSize)
      let img = newImage(svg)
      var pixels = newSeq[uint32](img.width * img.height)
      for i in 0 ..< pixels.len:
        let c = img.data[i]
        pixels[i] = (uint32(c.a) shl 24) or (uint32(c.r) shl 16) or
                    (uint32(c.g) shl 8) or uint32(c.b)
      iconImages[id] = IconBitmap(pixels: pixels, width: img.width, height: img.height)
    except CatchableError as e:
      echo "[icons] error loading ", svgPath, ": ", e.msg

proc drawIconBitmap(bitmap: IconBitmap; dst: uirelays.Rect; alpha: float = 1.0) =
  if bitmap == nil or bitmap.pixels.len == 0: return
  if alpha >= 1.0:
    let pixels = cast[ptr UncheckedArray[uint32]](addr bitmap.pixels[0])
    discard screen.drawRGBA(pixels, bitmap.width, bitmap.height, dst,
                            RGBAFormat.argbPremultiplied)
  else:
    # Pixels are premultiplied, so scaling every channel dims the icon.
    var dimmed = newSeq[uint32](bitmap.pixels.len)
    for i, p in bitmap.pixels:
      let a = uint32(float(p shr 24) * alpha)
      let r = uint32(float((p shr 16) and 0xFF) * alpha)
      let g = uint32(float((p shr 8) and 0xFF) * alpha)
      let b = uint32(float(p and 0xFF) * alpha)
      dimmed[i] = (a shl 24) or (r shl 16) or (g shl 8) or b
    let pixels = cast[ptr UncheckedArray[uint32]](addr dimmed[0])
    discard screen.drawRGBA(pixels, bitmap.width, bitmap.height, dst,
                            RGBAFormat.argbPremultiplied)

proc drawIcon*(id: IconId; x, y: int; alpha: float = 1.0) =
  if id == iiNone or id notin iconImages: return
  drawIconBitmap(iconImages[id], rect(x, y, IconSize, IconSize), alpha)

proc drawIconCentered*(id: IconId; bounds: uirelays.Rect; alpha: float = 1.0) =
  if id == iiNone or id notin iconImages: return
  let x = bounds.x + (bounds.w - IconSize) div 2
  let y = bounds.y + (bounds.h - IconSize) div 2
  drawIconBitmap(iconImages[id], rect(x, y, IconSize, IconSize), alpha)

proc hasIcon*(id: IconId): bool =
  id in iconImages
