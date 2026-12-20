## Tab Bar Component for uirelays
## Immediate-mode tab bar with fillRect + drawText

import std/options
import uirelays
import uirelays/[coords, screen]
import theme

const
  TabHeight = 32
  TabMinWidth = 120
  TabMaxWidth = 200
  TabPadding = 12
  CloseButtonSize = 16
  TabScrollStep = 40
  TabScrollButtonWidth = 26
  TabScrollFadeWidth = 16

type
  Tab* = ref object
    id*: string
    title*: string
    isModified*: bool
    isActive*: bool
    bounds*: Rect

  TabBar* = ref object
    tabs*: seq[Tab]
    activeTabId*: string
    bounds*: Rect
    scrollOffset*: int
    onTabChange*: proc(tabId: string)
    onTabClose*: proc(tabId: string)
    onTabMiddleClose*: proc(tabId: string)
    tabsDirty*: bool
    hoverCloseTabIndex*: int
    hoverScrollButton*: int
    contentWidth: int
    revealActive: bool

# Creation

proc newTab*(id, title: string): Tab =
  Tab(
    id: id,
    title: title,
    isModified: false,
    isActive: false,
    bounds: rect(0, 0, TabMinWidth, TabHeight)
  )

proc newTabBar*(): TabBar =
  TabBar(
    tabs: @[],
    activeTabId: "",
    bounds: rect(0, 0, 800, TabHeight),
    hoverCloseTabIndex: -1,
    hoverScrollButton: 0,
    scrollOffset: 0,
    contentWidth: 0,
    revealActive: false,
    onTabChange: nil,
    onTabClose: nil,
    tabsDirty: true
  )

# Management

proc addTab*(bar: TabBar, tab: Tab) =
  bar.tabs.add(tab)
  bar.tabsDirty = true
  if bar.activeTabId.len == 0:
    bar.activeTabId = tab.id
    tab.isActive = true
    bar.revealActive = true

proc addTab*(bar: TabBar, id, title: string): Tab =
  let tab = newTab(id, title)
  bar.addTab(tab)
  tab

proc removeTab*(bar: TabBar, tabId: string): bool =
  for i, tab in bar.tabs:
    if tab.id == tabId:
      bar.tabs.delete(i)
      bar.tabsDirty = true
      if bar.activeTabId == tabId:
        if bar.tabs.len > 0:
          let newIndex = min(i, bar.tabs.len - 1)
          bar.activeTabId = bar.tabs[newIndex].id
          bar.tabs[newIndex].isActive = true
          bar.revealActive = true
          if bar.onTabChange != nil:
            bar.onTabChange(bar.activeTabId)
        else:
          bar.activeTabId = ""
          bar.scrollOffset = 0
          bar.revealActive = false
      return true
  false

proc getTab*(bar: TabBar, tabId: string): Option[Tab] =
  for tab in bar.tabs:
    if tab.id == tabId:
      return some(tab)
  none(Tab)

proc getActiveTab*(bar: TabBar): Option[Tab] =
  bar.getTab(bar.activeTabId)

proc setActiveTab*(bar: TabBar, tabId: string): bool =
  let changed = bar.activeTabId != tabId
  var found = false
  for tab in bar.tabs:
    tab.isActive = (tab.id == tabId)
    if tab.id == tabId:
      bar.activeTabId = tabId
      found = true
  if found and changed:
    bar.tabsDirty = true
    bar.revealActive = true
  if found and changed and bar.onTabChange != nil:
    bar.onTabChange(tabId)
  found

proc clearTabs*(bar: TabBar) =
  bar.tabs.setLen(0)
  bar.activeTabId = ""
  bar.scrollOffset = 0
  bar.contentWidth = 0
  bar.revealActive = false
  bar.tabsDirty = true

proc updateTabTitle*(bar: TabBar, tabId, title: string) =
  for tab in bar.tabs:
    if tab.id == tabId:
      if tab.title != title:
        tab.title = title
        bar.tabsDirty = true
      break

proc updateTabModified*(bar: TabBar, tabId: string, modified: bool) =
  for tab in bar.tabs:
    if tab.id == tabId:
      if tab.isModified != modified:
        tab.isModified = modified
        bar.tabsDirty = true
      break

proc maxScroll(bar: TabBar): int =
  max(0, bar.contentWidth - bar.bounds.w)

proc canScrollLeft*(bar: TabBar): bool =
  bar.scrollOffset > 0

proc canScrollRight*(bar: TabBar): bool =
  bar.scrollOffset < bar.maxScroll

proc scrollLeftButtonBounds(bar: TabBar): Rect =
  rect(bar.bounds.x, bar.bounds.y, TabScrollButtonWidth, bar.bounds.h)

proc scrollRightButtonBounds(bar: TabBar): Rect =
  rect(bar.bounds.x + bar.bounds.w - TabScrollButtonWidth, bar.bounds.y,
       TabScrollButtonWidth, bar.bounds.h)

proc scrollBy*(bar: TabBar, delta: int): bool =
  let limit = bar.maxScroll
  if limit <= 0:
    return false
  let newOffset = clamp(bar.scrollOffset + delta, 0, limit)
  if newOffset == bar.scrollOffset:
    return false
  bar.scrollOffset = newOffset
  bar.tabsDirty = true
  bar.revealActive = false
  true

proc scrollPage(bar: TabBar, direction: int): bool =
  let step = max(TabMinWidth, bar.bounds.w div 2)
  bar.scrollBy(direction * step)

proc updateLayout*(bar: TabBar, font: Font) =
  var widths = newSeq[int](bar.tabs.len)
  var total = 0
  for i, tab in bar.tabs:
    let textWidth = measureText(font, tab.title).w + TabPadding * 2 + CloseButtonSize
    let width = clamp(textWidth, TabMinWidth, TabMaxWidth)
    widths[i] = width
    total += width
  bar.contentWidth = total
  let limit = bar.maxScroll
  if bar.revealActive:
    bar.revealActive = false
    let viewStart = bar.scrollOffset +
      (if bar.scrollOffset > 0: TabScrollButtonWidth else: 0)
    let viewEnd = bar.scrollOffset + bar.bounds.w -
      (if bar.scrollOffset < limit: TabScrollButtonWidth else: 0)
    var start = 0
    for i, tab in bar.tabs:
      let finish = start + widths[i]
      if tab.id == bar.activeTabId:
        if start < viewStart:
          bar.scrollOffset = max(0, start - TabScrollButtonWidth)
        elif finish > viewEnd:
          bar.scrollOffset = min(limit, finish - bar.bounds.w + TabScrollButtonWidth)
        break
      start = finish
  bar.scrollOffset = clamp(bar.scrollOffset, 0, limit)
  var x = bar.bounds.x - bar.scrollOffset
  for i, tab in bar.tabs:
    tab.bounds = rect(x, bar.bounds.y, widths[i], TabHeight)
    x += widths[i]

proc setBounds*(bar: TabBar, bounds: Rect) =
  if bar.bounds != bounds:
    bar.bounds = bounds
    bar.tabsDirty = true
    bar.revealActive = true

proc handleWheel*(bar: TabBar, e: Event): bool =
  ## Horizontal scroll via mouse wheel or touchpad. Vertical wheel and
  ## vertical two-finger swipes move through tabs, and horizontal touchpad
  ## swipes are accepted directly. Returns true when the event belongs to an
  ## overflowing tab bar, even at a scroll boundary.
  if bar.maxScroll <= 0:
    return false
  # macOS already inverts scrollingDeltaX/Y according to the system
  # "natural scrolling" preference. Both axes share the same convention
  # (positive = scroll up/left = towards earlier content), so apply the same
  # sign to horizontal and vertical deltas.
  let deltaLines =
    if abs(e.x) > abs(e.y): e.x * 3
    else: wheelLines(e)
  discard bar.scrollBy(-deltaLines * TabScrollStep)
  true

# Input

type
  TabHitKind* = enum
    thNone
    thTab
    thClose
    thScrollLeft
    thScrollRight

proc closeBounds(tab: Tab): Rect =
  rect(
    tab.bounds.x + tab.bounds.w - CloseButtonSize - 6,
    tab.bounds.y + (TabHeight - CloseButtonSize) div 2,
    CloseButtonSize,
    CloseButtonSize
  )

proc hitTest*(bar: TabBar; pos: Point): tuple[kind: TabHitKind; tabId: string; index: int] =
  ## Single source of truth for tab and close-button hit testing. Used by both
  ## input handling and the app's centralized hit tester / cursor resolution.
  result = (thNone, "", -1)
  if not bar.bounds.contains(pos):
    return
  if bar.canScrollLeft and bar.scrollLeftButtonBounds.contains(pos):
    return (thScrollLeft, "", -1)
  if bar.canScrollRight and bar.scrollRightButtonBounds.contains(pos):
    return (thScrollRight, "", -1)
  for i, tab in bar.tabs:
    if tab.bounds.contains(pos):
      if closeBounds(tab).contains(pos):
        return (thClose, tab.id, i)
      return (thTab, tab.id, i)

proc handleMouse*(bar: TabBar, pos: Point, pressed: bool, button: MouseButton = LeftButton): bool =
  if not bar.bounds.contains(pos):
    return false
  let hit = bar.hitTest(pos)
  if hit.kind == thScrollLeft:
    if pressed and button == LeftButton:
      discard bar.scrollPage(-1)
    return true
  if hit.kind == thScrollRight:
    if pressed and button == LeftButton:
      discard bar.scrollPage(1)
    return true
  if hit.kind == thTab:
    let tab = bar.tabs[hit.index]
    if pressed and button == MiddleButton:
      if bar.onTabMiddleClose != nil:
        bar.onTabMiddleClose(tab.id)
      elif bar.onTabClose != nil:
        bar.onTabClose(tab.id)
      else:
        discard bar.removeTab(tab.id)
      return true
    if pressed and button == LeftButton:
      discard bar.setActiveTab(tab.id)
    return true
  elif hit.kind == thClose:
    let tab = bar.tabs[hit.index]
    if pressed and button == LeftButton:
      if bar.onTabClose != nil:
        bar.onTabClose(tab.id)
      else:
        discard bar.removeTab(tab.id)
      return true
    return true
  true

proc handleHover*(bar: TabBar, pos: Point) =
  bar.hoverCloseTabIndex = -1
  bar.hoverScrollButton = 0
  if not bar.bounds.contains(pos):
    return
  let hit = bar.hitTest(pos)
  if hit.kind == thClose:
    bar.hoverCloseTabIndex = hit.index
  elif hit.kind == thScrollLeft:
    bar.hoverScrollButton = -1
  elif hit.kind == thScrollRight:
    bar.hoverScrollButton = 1

# Rendering

proc drawScrollChevron(bounds: Rect, direction: int, ink: Color) =
  let cy = bounds.y + (bounds.h - 1) div 2
  let cx = bounds.x + bounds.w div 2
  let tipX = cx + direction * 3
  let tailX = cx - direction * 3
  for dx in 0 .. 1:
    drawLine(tailX + dx, cy - 5, tipX + dx, cy, ink)
    drawLine(tipX + dx, cy, tailX + dx, cy + 5, ink)

proc drawScrollButton(bar: TabBar, bounds: Rect, direction: int) =
  let surfaceHover = currentTheme.getColor(tcSurfaceHover)
  let bgColor = currentTheme.getColor(tcBackground)
  let hovered = bar.hoverScrollButton == direction
  let scrim = if hovered: surfaceHover else: bgColor

  # A single smooth scrim fades from opaque at the outer edge to transparent
  # over the adjacent tab content. Opacity stays solid until the fade starts
  # with zero slope, so there is no visible edge or border beside the button.
  let totalW = TabScrollButtonWidth + TabScrollFadeWidth
  for i in 0 ..< totalW:
    let d = i
    var alpha = 255.0
    if d > TabScrollButtonWidth:
      let t = float(d - TabScrollButtonWidth) / float(TabScrollFadeWidth)
      let eased = t * t * (3.0 - 2.0 * t)
      alpha = 255.0 * (1.0 - eased)
    let a = uint8(clamp(int(alpha + 0.5), 0, 255))
    if a == 0:
      continue
    let x = if direction < 0:
      bounds.x + i
    else:
      bounds.x + bounds.w - 1 - i
    fillRect(rect(x, bounds.y, 1, bounds.h),
             color(scrim.r, scrim.g, scrim.b, a))

  let ink = if hovered:
    currentTheme.getColor(tcText)
  else:
    currentTheme.getColor(tcTextSecondary)
  drawScrollChevron(bounds, direction, ink)

proc render*(bar: TabBar, font: Font, bounds: Rect) =
  if bar.tabs.len == 0:
    return
  if bar.bounds != bounds:
    bar.bounds = bounds
    bar.tabsDirty = true
    bar.revealActive = true
  if bar.tabsDirty:
    bar.updateLayout(font)
    bar.tabsDirty = false

  let bgColor = currentTheme.getColor(tcBackground)
  let surfaceColor = currentTheme.getColor(tcSurface)
  let borderColor = currentTheme.getColor(tcBorder)
  let accentColor = currentTheme.getColor(tcAccent)
  let textColor = currentTheme.getColor(tcText)
  let warningColor = currentTheme.getColor(tcWarning)

  saveState()
  setClipRect(bar.bounds)
  fillRect(bar.bounds, bgColor)
  fillRect(rect(bar.bounds.x, bar.bounds.y + TabHeight - 1, bar.bounds.w, 1), borderColor)

  for i, tab in bar.tabs:
    if tab.bounds.x + tab.bounds.w <= bar.bounds.x or tab.bounds.x >= bar.bounds.x + bar.bounds.w:
      continue

    let tabBg = if tab.isActive: bgColor else: surfaceColor
    fillRect(tab.bounds, tabBg)

    if tab.isActive:
      fillRect(rect(tab.bounds.x, tab.bounds.y, tab.bounds.w, 2), accentColor)

    if not tab.isActive:
      fillRect(rect(tab.bounds.x + tab.bounds.w - 1, tab.bounds.y + 4, 1, TabHeight - 8), borderColor)

    var titleX = tab.bounds.x + TabPadding
    if tab.isModified:
      fillRect(rect(titleX, tab.bounds.y + TabHeight div 2 - 3, 6, 6), warningColor)
      titleX += 10

    let maxTextWidth = tab.bounds.w - TabPadding * 2 - CloseButtonSize - (if tab.isModified: 10 else: 0)
    var displayTitle = tab.title
    let ellipsis = "..."
    while displayTitle.len > 0 and measureText(font, displayTitle & ellipsis).w > maxTextWidth:
      displayTitle = displayTitle[0..^2]
    if displayTitle.len < tab.title.len:
      displayTitle = displayTitle & ellipsis

    let textY = tab.bounds.y + (TabHeight - currentTheme.fontSize) div 2
    discard drawText(font, titleX, textY, displayTitle, textColor, color(0, 0, 0, 0))

    let closeBounds = rect(
      tab.bounds.x + tab.bounds.w - CloseButtonSize - 6,
      tab.bounds.y + (TabHeight - CloseButtonSize) div 2,
      CloseButtonSize,
      CloseButtonSize
    )
    let closeBg = if bar.hoverCloseTabIndex == i:
      currentTheme.getColor(tcSurfaceHover)
    else:
      currentTheme.getColor(tcBackground)
    fillRect(closeBounds, closeBg)
    let closeText = "×"
    let closeExt = measureText(font, closeText)
    let closeTextX = closeBounds.x + (closeBounds.w - closeExt.w) div 2
    let closeTextY = closeBounds.y + (closeBounds.h - closeExt.h) div 2
    let closeFg = if bar.hoverCloseTabIndex == i:
      currentTheme.getColor(tcText)
    else:
      currentTheme.getColor(tcTextSecondary)
    discard drawText(font, closeTextX, closeTextY, closeText, closeFg, color(0, 0, 0, 0))

  let showLeft = bar.canScrollLeft
  let showRight = bar.canScrollRight
  if showLeft:
    bar.drawScrollButton(bar.scrollLeftButtonBounds, -1)
  if showRight:
    bar.drawScrollButton(bar.scrollRightButtonBounds, 1)
  restoreState()
