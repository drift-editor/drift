## Status Bar Component
## Bottom status bar showing editor information with left/right alignment

import std/math
import uirelays/[coords, screen]
import theme, icons

const
  StatusBarHeight* = 26
  SectionPadding* = 16
  StatusDotRadius* = 4
  StatusDotGap* = 6

type
  StatusBar* = ref object
    leftSections*: seq[string]
    rightSections*: seq[string]
    leftIcons*: seq[IconId]   ## parallel to leftSections; iiNone = no icon
    leftColors*: seq[Color]   ## parallel to leftSections; zero color = use default
    rightIcons*: seq[IconId]  ## parallel to rightSections
    rightColors*: seq[Color]  ## parallel to rightSections
    rightCompact*: seq[bool]  ## parallel to rightSections; icon-only section
    lspStatusColor*: Color    ## filled status dot after the LSP section (alpha 0 = none)
    hoverRightIndex*: int     ## -1 = none
    activeRightIndex*: int    ## -1 = none
    lspIndex*: int            ## -1 = not present
    dapIndex*: int            ## -1 = not present
    aiIndex*: int             ## -1 = not present
    terminalIndex*: int       ## -1 = not present
    remoteIndex*: int         ## -1 = not present
    remoteStatusColor*: Color ## dot on remote icon; alpha 0 = hidden
    lineEndingIndex*: int     ## -1 = not present
    encodingIndex*: int       ## -1 = not present
    rightSectionBounds*: seq[Rect]  ## computed during render, parallel to rightSections

proc newStatusBar*(): StatusBar =
  StatusBar(leftSections: @[], rightSections: @[], leftIcons: @[], leftColors: @[],
            rightIcons: @[], rightColors: @[], rightCompact: @[],
            lspStatusColor: color(0, 0, 0, 0),
            hoverRightIndex: -1, activeRightIndex: -1, lspIndex: -1, dapIndex: -1,
            aiIndex: -1, terminalIndex: -1, remoteIndex: -1,
            remoteStatusColor: color(0, 0, 0, 0), lineEndingIndex: -1, encodingIndex: -1)

proc rightSectionWidth*(bar: StatusBar; font: Font; i: int): int =
  ## Width of right section i, including its icon and (for the LSP section)
  ## its status dot. Shared by rendering and click hit-testing.
  if i < 0 or i >= bar.rightSections.len: return 0
  let icon = if i < bar.rightIcons.len: bar.rightIcons[i] else: iiNone
  if i < bar.rightCompact.len and bar.rightCompact[i] and icon != iiNone:
    return 16 + SectionPadding * 2
  let ext = font.measureText(bar.rightSections[i])
  result = ext.w + SectionPadding * 2
  if icon != iiNone:
    result += 16 + 4
  if i == bar.lspIndex and bar.lspStatusColor.a > 0:
    result += StatusDotGap + StatusDotRadius * 2 + 1

proc fillStatusDot(cx, cy, radius: int; color: Color) =
  for dy in -radius .. radius:
    let dx = int(sqrt(float(radius * radius - dy * dy)))
    fillRect(rect(cx - dx, cy + dy, dx * 2 + 1, 1), color)

proc render*(bar: StatusBar, font: Font, bounds: Rect) =
  fillRect(bounds, currentTheme.getColor(tcSurface))
  fillRect(rect(bounds.x, bounds.y, bounds.w, 1), currentTheme.getColor(tcBorder))

  let fm = font.getFontMetrics()
  let textY = bounds.y + (StatusBarHeight - fm.lineHeight) div 2
  let iconY = bounds.y + (StatusBarHeight - 16) div 2
  let hoverBg = currentTheme.getColor(tcSurfaceHover)
  let accentC = currentTheme.getColor(tcAccent)
  let textC = currentTheme.getColor(tcText)

  var x = bounds.x + SectionPadding
  for i, text in bar.leftSections:
    let icon = if i < bar.leftIcons.len: bar.leftIcons[i] else: iiNone
    if icon != iiNone:
      drawIcon(icon, x, iconY)
      x += 16 + 4
    let textColor = if i < bar.leftColors.len and bar.leftColors[i] != color(0, 0, 0, 0):
      bar.leftColors[i]
    else:
      textC
    let ext = font.drawText(x, textY, text, textColor, color(0, 0, 0, 0))
    x += ext.w + SectionPadding * 2
    if i < bar.leftSections.len - 1:
      fillRect(rect(x - SectionPadding, bounds.y + 4, 1, StatusBarHeight - 8), currentTheme.getColor(tcBorder))

  var rightWidth = 0
  var sectionWidths: seq[int]
  for i in 0 ..< bar.rightSections.len:
    let sectionW = bar.rightSectionWidth(font, i)
    sectionWidths.add(sectionW)
    rightWidth += sectionW

  bar.rightSectionBounds = newSeq[Rect](bar.rightSections.len)
  x = bounds.x + bounds.w - rightWidth
  for i, text in bar.rightSections:
    let sectionW = sectionWidths[i]
    let isHovered = i == bar.hoverRightIndex
    let isActive = i == bar.activeRightIndex
    let icon = if i < bar.rightIcons.len: bar.rightIcons[i] else: iiNone
    let compact = i < bar.rightCompact.len and bar.rightCompact[i] and
                  icon != iiNone

    # Hover / active background pill
    if isHovered or isActive:
      let padX = if compact: 8 elif isActive: 4 else: 2
      let padY = if compact or isActive: 4 else: 2
      let pillAlpha = if isActive: 40 else: 25
      var pillColor = hoverBg
      if isActive:
        pillColor = color(accentC.r, accentC.g, accentC.b, uint8(pillAlpha))
      else:
        pillColor = color(hoverBg.r, hoverBg.g, hoverBg.b, uint8(pillAlpha))
      fillRect(rect(x + padX, bounds.y + padY,
                    sectionW - padX * 2, StatusBarHeight - padY * 2), pillColor)

    if compact:
      drawIcon(icon, x + (sectionW - 16) div 2, iconY)
      if i == bar.remoteIndex and bar.remoteStatusColor.a > 0:
        fillStatusDot(x + sectionW div 2 + 7, iconY + 2, 3, bar.remoteStatusColor)
    else:
      let iconX = x + SectionPadding
      if icon != iiNone:
        drawIcon(icon, iconX, iconY)

      let textX = if icon != iiNone: iconX + 16 + 4 else: iconX
      let textColor = if isActive:
        accentC
      elif i < bar.rightColors.len and bar.rightColors[i] != color(0, 0, 0, 0):
        bar.rightColors[i]
      else:
        textC
      let textExt = font.drawText(textX, textY, text, textColor, color(0, 0, 0, 0))
      if i == bar.lspIndex and bar.lspStatusColor.a > 0:
        let dotCx = textX + textExt.w + StatusDotGap + StatusDotRadius
        let dotCy = bounds.y + StatusBarHeight div 2
        fillStatusDot(dotCx, dotCy, StatusDotRadius, bar.lspStatusColor)
    bar.rightSectionBounds[i] = rect(x, bounds.y, sectionW, bounds.h)
    x += sectionW
    if i < bar.rightSections.len - 1:
      fillRect(rect(x, bounds.y + 4, 1, StatusBarHeight - 8), currentTheme.getColor(tcBorder))
