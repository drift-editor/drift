## Remote Access dialog: QR code, LAN URL, start/stop and copy controls.

import uirelays
import uirelays/screen
import uirelays/input
import QRgen
from QRgen/private/Drawing import `[]`
import theme, icons
import ../utils/text

const
  DialogW = 460
  DialogH = 430

type
  RemoteDialog* = ref object
    isVisible*: bool
    bounds*: Rect
    font*: Font
    running*: bool
    urlText*: string
    statusText*: string
    clientsText*: string
    qr*: DrawedQRCode
    hasQr*: bool
    qrCacheKey*: string
    hoverBtn*: string
    copiedUntil*: int
    onToggleServer*: proc()
    onClose*: proc()

proc newRemoteDialog*(font: Font): RemoteDialog =
  RemoteDialog(
    isVisible: false,
    bounds: rect(0, 0, DialogW, DialogH),
    font: font,
    qr: DrawedQRCode(version: 1),
    hasQr: false,
    statusText: "Stopped",
    clientsText: ""
  )

proc centerOnScreen*(dialog: RemoteDialog, screenW, screenH: int) =
  dialog.bounds.x = max(0, (screenW - DialogW) div 2)
  dialog.bounds.y = max(0, (screenH - DialogH) div 2)
  dialog.bounds.w = DialogW
  dialog.bounds.h = DialogH

proc show*(dialog: RemoteDialog, screenW, screenH: int) =
  dialog.centerOnScreen(screenW, screenH)
  dialog.isVisible = true
  dialog.hoverBtn = ""

proc hide*(dialog: RemoteDialog) =
  dialog.isVisible = false
  if dialog.onClose != nil:
    dialog.onClose()

proc updateState*(dialog: RemoteDialog, running: bool, url, statusExtra: string,
                  clients: int) =
  dialog.running = running
  dialog.urlText = url
  dialog.statusText = if running: "Listening" else: "Stopped"
  dialog.clientsText = statusExtra & (if running: "  |  Devices connected: " & $clients else: "")
  if running and url.len > 0 and dialog.qrCacheKey != url:
    try:
      dialog.qr = newQR(url, ecLevel = qrECM)
      dialog.hasQr = true
      dialog.qrCacheKey = url
    except CatchableError:
      dialog.hasQr = false
  elif not running:
    dialog.hasQr = false
    dialog.qrCacheKey = ""

proc startStopRect(dialog: RemoteDialog): Rect =
  rect(dialog.bounds.x + 20, dialog.bounds.y + dialog.bounds.h - 62, 130, 34)

proc copyUrlRect(dialog: RemoteDialog): Rect =
  rect(dialog.bounds.x + 162, dialog.bounds.y + dialog.bounds.h - 62, 130, 34)

proc closeRect(dialog: RemoteDialog): Rect =
  rect(dialog.bounds.x + 304, dialog.bounds.y + dialog.bounds.h - 62, 130, 34)

proc closeIconRect(dialog: RemoteDialog): Rect =
  rect(dialog.bounds.x + dialog.bounds.w - 38, dialog.bounds.y + 8, 28, 28)

proc handleInput*(dialog: RemoteDialog, e: Event): bool =
  if not dialog.isVisible:
    return false
  case e.kind
  of KeyDownEvent:
    if e.key == KeyEsc:
      dialog.hide()
      return true
    if e.key == KeyEnter:
      if dialog.onToggleServer != nil:
        dialog.onToggleServer()
      return true
    if e.key == KeyC and (CtrlPressed in e.mods or GuiPressed in e.mods):
      if dialog.urlText.len > 0:
        putClipboardText(dialog.urlText)
        dialog.copiedUntil = getTicks() + 1500
      return true
  of MouseMoveEvent:
    dialog.hoverBtn = ""
    if dialog.startStopRect().contains(point(e.x, e.y)): dialog.hoverBtn = "startstop"
    elif dialog.copyUrlRect().contains(point(e.x, e.y)): dialog.hoverBtn = "copy"
    elif dialog.closeRect().contains(point(e.x, e.y)): dialog.hoverBtn = "close"
    elif dialog.closeIconRect().contains(point(e.x, e.y)): dialog.hoverBtn = "x"
    return true
  of MouseDownEvent:
    if not dialog.bounds.contains(point(e.x, e.y)):
      dialog.hide()
      return true
    if dialog.closeRect().contains(point(e.x, e.y)) or
       dialog.closeIconRect().contains(point(e.x, e.y)):
      dialog.hide()
      return true
    if dialog.startStopRect().contains(point(e.x, e.y)):
      if dialog.onToggleServer != nil:
        dialog.onToggleServer()
      return true
    if dialog.copyUrlRect().contains(point(e.x, e.y)):
      if dialog.urlText.len > 0:
        putClipboardText(dialog.urlText)
        dialog.copiedUntil = getTicks() + 1500
      return true
    return true
  of MouseWheelEvent:
    return true
  else:
    discard
  true

proc drawButton(font: Font, r: Rect, label: string, hovered, primary: bool) =
  let bg = if primary:
             (if hovered: currentTheme.getColor(tcAccentHover) else: currentTheme.getColor(tcAccent))
           elif hovered:
             currentTheme.getColor(tcSurfaceHover)
           else:
             currentTheme.getColor(tcSurface)
  let fg = if primary: color(255, 255, 255, 255) else: currentTheme.getColor(tcText)
  let borderC = if primary: bg else: currentTheme.getColor(tcBorder)
  fillRect(r, bg)
  fillRect(rect(r.x, r.y, r.w, 1), borderC)
  fillRect(rect(r.x, r.y + r.h - 1, r.w, 1), borderC)
  fillRect(rect(r.x, r.y, 1, r.h), borderC)
  fillRect(rect(r.x + r.w - 1, r.y, 1, r.h), borderC)
  let tw = font.measureText(label).w
  discard font.drawText(r.x + (r.w - tw) div 2, r.y + (r.h - font.getFontMetrics().lineHeight) div 2,
                        label, fg, bg)

proc render*(dialog: RemoteDialog, viewportW, viewportH: int) =
  if not dialog.isVisible:
    return
  if dialog.copiedUntil > 0 and getTicks() > dialog.copiedUntil:
    dialog.copiedUntil = 0

  let bg = currentTheme.getColor(tcSurface)
  let borderC = currentTheme.getColor(tcBorder)
  let textC = currentTheme.getColor(tcText)
  let textMuted = currentTheme.getColor(tcTextSecondary)
  let okC = currentTheme.getColor(tcSuccess)
  let fm = dialog.font.getFontMetrics()

  fillRect(rect(0, 0, viewportW, viewportH), color(0, 0, 0, 128))
  fillRect(dialog.bounds, bg)
  fillRect(rect(dialog.bounds.x, dialog.bounds.y, dialog.bounds.w, 1), borderC)
  fillRect(rect(dialog.bounds.x, dialog.bounds.y + dialog.bounds.h - 1, dialog.bounds.w, 1), borderC)
  fillRect(rect(dialog.bounds.x, dialog.bounds.y, 1, dialog.bounds.h), borderC)
  fillRect(rect(dialog.bounds.x + dialog.bounds.w - 1, dialog.bounds.y, 1, dialog.bounds.h), borderC)

  discard dialog.font.drawText(dialog.bounds.x + 20, dialog.bounds.y + 14, "Remote Access", textC, bg)
  if dialog.hoverBtn == "x":
    fillRect(dialog.closeIconRect(), currentTheme.getColor(tcSurfaceHover))
  drawIconCentered(iiClose, dialog.closeIconRect())
  fillRect(rect(dialog.bounds.x, dialog.bounds.y + 42, dialog.bounds.w, 1), borderC)

  var y = dialog.bounds.y + 58
  let statusColor = if dialog.running: okC else: textMuted
  fillRect(rect(dialog.bounds.x + 22, y + 5, 8, 8), statusColor)
  discard dialog.font.drawText(dialog.bounds.x + 36, y, dialog.statusText, textC, bg)
  let sw = dialog.font.measureText(dialog.statusText).w
  if dialog.clientsText.len > 0:
    discard dialog.font.drawText(dialog.bounds.x + 44 + sw, y, dialog.clientsText, textMuted, bg)

  y += 30
  if dialog.running and dialog.hasQr:
    let quiet = 4
    let matrixSize = int(dialog.qr.drawing.size)
    let totalModules = matrixSize + quiet * 2
    let scale = max(2, 164 div totalModules)
    let boxSize = totalModules * scale
    let boxX = dialog.bounds.x + (dialog.bounds.w - boxSize) div 2
    fillRect(rect(boxX, y, boxSize, boxSize), color(255, 255, 255, 255))
    for my in 0 ..< matrixSize:
      for mx in 0 ..< matrixSize:
        if dialog.qr.drawing[uint8(mx), uint8(my)]:
          fillRect(rect(boxX + (mx + quiet) * scale, y + (my + quiet) * scale, scale, scale),
                   color(20, 20, 25, 255))

    let urlY = y + boxSize + 12
    let maxUrlW = dialog.bounds.w - 40
    let shownUrl = truncateText(dialog.urlText, dialog.font, maxUrlW)
    let urlW = dialog.font.measureText(shownUrl).w
    discard dialog.font.drawText(dialog.bounds.x + (dialog.bounds.w - urlW) div 2, urlY,
                                 shownUrl, textC, bg)
    let hintY = urlY + fm.lineHeight + 4
    discard dialog.font.drawText(dialog.bounds.x + 20, hintY,
      truncateText("Scan with phone camera on the same Wi-Fi to connect.", dialog.font, dialog.bounds.w - 40),
      textMuted, bg)
  else:
    let msg = "Server is stopped."
    discard dialog.font.drawText(dialog.bounds.x + 20, y + 60, msg, textC, bg)
    let hint1 = "Start the server to generate a scannable link for your phone."
    discard dialog.font.drawText(dialog.bounds.x + 20, y + 60 + fm.lineHeight * 2, hint1, textMuted, bg)
    let warn = "Only run on a trusted Wi-Fi network. Anyone with the token link can connect."
    discard dialog.font.drawText(dialog.bounds.x + 20, y + 60 + fm.lineHeight * 3,
      truncateText(warn, dialog.font, dialog.bounds.w - 40), textMuted, bg)

  if dialog.copiedUntil > 0 and dialog.urlText.len > 0:
    drawButton(dialog.font, dialog.copyUrlRect(), "Copied!", dialog.hoverBtn == "copy", false)
  else:
    drawButton(dialog.font, dialog.copyUrlRect(), "Copy URL", dialog.hoverBtn == "copy", false)
  drawButton(dialog.font, dialog.startStopRect(),
             if dialog.running: "Stop" else: "Start", dialog.hoverBtn == "startstop", true)
  drawButton(dialog.font, dialog.closeRect(), "Close", dialog.hoverBtn == "close", false)
