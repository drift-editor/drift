## Tab bar overflow tests

import uirelays
import ../src/ui/tabs

proc check(condition: bool; message: string) =
  if not condition:
    echo "FAIL: ", message
    quit(1)

proc ids(bar: TabBar): seq[string] =
  for tab in bar.tabs:
    result.add tab.id

fontRelays.measureText = proc(f: Font; text: string): TextExtent =
  TextExtent(w: text.len * 10, h: 16)

var clipCalls = 0
var saveCalls = 0
var restoreCalls = 0
windowRelays.saveState = proc() = inc saveCalls
windowRelays.restoreState = proc() = inc restoreCalls
windowRelays.setClipRect = proc(r: Rect) =
  check(r.w > 0 and r.h > 0, "clip rect is valid")
  inc clipCalls

let bar = newTabBar()
let font = Font(1)
let barBounds = rect(10, 40, 500, 32)
bar.setBounds(barBounds)
for i in 0 ..< 10:
  discard bar.addTab($i, "file" & $i)

bar.updateLayout(font)
check(bar.tabs.len == 10, "all tabs retained")
check(bar.tabs[0].bounds.x == barBounds.x, "first tab starts at bar left")
check(bar.tabs[^1].bounds.x + bar.tabs[^1].bounds.w > barBounds.x + barBounds.w,
      "tabs overflow before scrolling")

var wheel = Event(kind: MouseWheelEvent, y: -1)
check(bar.handleWheel(wheel), "wheel is consumed by overflowing bar")
check(bar.scrollOffset > 0, "wheel scrolls forward")
check(bar.scrollOffset == 120, "one wheel notch scrolls by a fixed step")

# Touchpad horizontal swipe deltas are handled as well as vertical ones.
# As with scrollingDeltaY, positive scrollingDeltaX scrolls towards earlier
# content once AppKit applies the system scrolling-direction setting.
var swipeBack = Event(kind: MouseWheelEvent, x: 1)
check(bar.handleWheel(swipeBack), "horizontal touchpad swipe is consumed")
check(bar.scrollOffset == 0, "positive horizontal delta scrolls back")
var swipeForward = Event(kind: MouseWheelEvent, x: -1)
check(bar.handleWheel(swipeForward), "opposite horizontal swipe is consumed")
check(bar.scrollOffset == 120, "negative horizontal delta scrolls forward")

for _ in 0 ..< 20:
  discard bar.handleWheel(wheel)
bar.updateLayout(font)
check(bar.scrollOffset == 1200 - barBounds.w, "scroll clamps to content end")
check(bar.tabs[^1].bounds.x + bar.tabs[^1].bounds.w == barBounds.x + barBounds.w,
      "last tab aligns with bar right at max scroll")

# Overflow affordances reflect scroll boundaries and respond to input.
check(bar.canScrollLeft and not bar.canScrollRight,
      "only the left scroll button is shown at the end")
let leftButtonPoint = point(barBounds.x + 5, barBounds.y + 5)
check(bar.hitTest(leftButtonPoint).kind == thScrollLeft,
      "left scroll button is hit-testable")
bar.handleHover(leftButtonPoint)
check(bar.hoverScrollButton == -1, "left scroll button reports hover")
let beforePage = bar.scrollOffset
check(bar.handleMouse(leftButtonPoint, true, LeftButton),
      "left scroll button consumes clicks")
check(bar.scrollOffset < beforePage, "left scroll button scrolls back")
bar.updateLayout(font)
check(bar.canScrollRight, "right scroll button appears mid-scroll")

let rightButtonPoint = point(barBounds.x + barBounds.w - 5, barBounds.y + 5)
check(bar.hitTest(rightButtonPoint).kind == thScrollRight,
      "right scroll button is hit-testable")
bar.handleHover(rightButtonPoint)
check(bar.hoverScrollButton == 1, "right scroll button reports hover")
check(bar.handleMouse(rightButtonPoint, true, LeftButton),
      "right scroll button consumes clicks")
check(bar.scrollOffset == 1200 - barBounds.w,
      "right scroll button scrolls to the end")
bar.updateLayout(font)
bar.handleHover(point(0, 0))
check(bar.hoverScrollButton == 0, "hover clears when leaving the bar")

# Scrolling away from the active tab is allowed.
check(bar.scrollOffset > 0, "bar remains scrolled")
check(not bar.tabs[0].bounds.contains(point(barBounds.x + 1, barBounds.y + 1)),
      "first tab is clipped by scrolling")

# Activating a tab brings it into view when it is off-screen.
check(bar.setActiveTab("9"), "activate last tab while scrolled to the end")
bar.updateLayout(font)
check(bar.scrollOffset == 1200 - barBounds.w, "active tab already visible keeps scroll")
check(bar.setActiveTab("0"), "activate first tab")
bar.updateLayout(font)
check(bar.scrollOffset == 0, "active tab scrolls into view")
check(bar.tabs[0].bounds.x == barBounds.x, "first tab visible after activation")

# Hit testing stays inside the bar viewport after scrolling.
check(bar.setActiveTab("9"), "activate last tab")
bar.updateLayout(font)
check(bar.scrollOffset == 1200 - barBounds.w, "last tab revealed at max scroll")
check(bar.hitTest(point(barBounds.x + barBounds.w - 10, barBounds.y + 10)).tabId == "9",
      "visible scrolled tab is hit-testable")
check(bar.hitTest(point(barBounds.x - 50, barBounds.y + 10)).kind == thNone,
      "clicks outside the bar are ignored")

# Rendering clips to the bar bounds and restores state.
bar.render(font, barBounds)
check(clipCalls == 1, "render clips to the tab bar bounds")
check(saveCalls == 1 and restoreCalls == 1, "render restores clip state")

# Pinned tabs stay before unpinned tabs and are exposed in tab state.
let pbar = newTabBar()
pbar.setBounds(rect(0, 0, 400, 32))
for i in 0 ..< 4:
  discard pbar.addTab($i, "t" & $i)
pbar.updateLayout(font)
check(pbar.setTabPinned("2", true), "pin tab")
check(pbar.isTabPinned("2") and pbar.pinnedCount == 1, "pinned state set")
check(ids(pbar) == @["2", "0", "1", "3"], "pinned tab moves before unpinned tabs")
check(pbar.setTabPinned("3", true), "pin second tab")
check(ids(pbar) == @["2", "3", "0", "1"], "multiple pinned tabs keep insertion order")
let pinnedLate = newTab("4", "t4")
pinnedLate.isPinned = true
pbar.addTab(pinnedLate)
check(ids(pbar) == @["2", "3", "4", "0", "1"], "newly added pinned tab joins pinned group")
check(pbar.setTabPinned("2", false), "unpin tab")
check(ids(pbar) == @["3", "4", "2", "0", "1"], "unpinned tab leaves pinned group")
check(pbar.toggleTabPinned("0"), "toggle pin on")
check(pbar.isTabPinned("0") and ids(pbar)[^1] == "1", "toggle places pinned tab before unpinned")

# Reordering keeps the pinned-before-unpinned invariant and moves within groups.
check(pbar.moveTabTo("1", 0), "move unpinned tab to front")
check(ids(pbar) == @["3", "4", "0", "1", "2"], "unpinned tab cannot jump ahead of pinned tabs")
check(pbar.moveTabTo("2", 2), "move unpinned tab left")
check(ids(pbar)[0 .. 1] == @["3", "4"], "pinned group stays fixed while unpinned reorder")
check(pbar.moveTabBy("0", -1), "move pinned tab left")
check(ids(pbar)[0 .. 2] == @["3", "0", "4"], "pinned tabs reorder inside pinned group")
check(not pbar.moveTabBy("3", -1), "first pinned tab cannot move further left")
check(not pbar.moveTabBy("4", 1), "last pinned tab cannot cross into unpinned group")
check(not pbar.moveTabBy("2", -1), "first unpinned tab cannot cross into pinned group")

# Drag state computes an insertion slot and renders an indicator index.
discard pbar.setActiveTab("0")
pbar.updateLayout(font)
check(pbar.insertionIndexAt(pbar.bounds.x + 5) == 0, "insertion at tab start")
check(pbar.insertionIndexAt(pbar.tabs[1].bounds.x + pbar.tabs[1].bounds.w div 2 - 1) == 1,
      "insertion before midpoint is left slot")
check(pbar.insertionIndexAt(pbar.bounds.x + 399) == pbar.tabs.len or
      pbar.insertionIndexAt(pbar.bounds.x + 399) >= 0, "insertion index is valid")
check(pbar.startTabDrag("0"), "start drag")
check(pbar.draggingTabId == "0" and pbar.dropIndex == -1, "drag starts without indicator")
let targetIdx = pbar.updateTabDrag(pbar.tabs[0].bounds.x + pbar.tabs[0].bounds.w + 5)
check(targetIdx >= 0 and pbar.dropIndex == targetIdx, "drag updates insertion indicator")
check(pbar.autoScrollForDrag(pbar.bounds.x + pbar.bounds.w - 4), "drag near right edge scrolls")
check(pbar.scrollOffset > 0, "overflow scroll follows drag")
pbar.updateLayout(font)
check(pbar.autoScrollForDrag(pbar.bounds.x + 4), "drag near left edge scrolls back")
check(pbar.scrollOffset == 0, "drag scroll returns to start")
pbar.updateLayout(font)
pbar.render(font, pbar.bounds)  # exercises insertion indicator rendering
pbar.cancelTabDrag()
check(pbar.draggingTabId.len == 0 and pbar.dropIndex == -1, "cancel clears drag state")

# Bulk-close target selection protects pinned tabs by default.
let bbar = newTabBar()
bbar.setBounds(rect(0, 0, 800, 32))
for i in 0 ..< 5:
  discard bbar.addTab($i, "b" & $i)
discard bbar.setTabPinned("0", true)
bbar.updateTabModified("2", true)
bbar.updateTabModified("4", true)
check(bbar.bulkCloseTargets("2", bcmOthers) == @["1", "3", "4"],
      "Close Others skips pinned and anchor tabs")
check(bbar.bulkCloseTargets("2", bcmRight) == @["3", "4"],
      "Close to the Right skips pinned and keeps left tabs")
check(bbar.bulkCloseTargets("0", bcmRight) == @["1", "2", "3", "4"],
      "Close to the Right from pinned anchor closes unpinned right tabs")
check(bbar.bulkCloseTargets("2", bcmSaved) == @["1", "3"],
      "Close Saved skips modified and pinned tabs")
check(bbar.bulkCloseTargets("2", bcmAll) == @["1", "2", "3", "4"],
      "Close All skips pinned tabs")
check(bbar.bulkCloseTargets("2", bcmAll, includePinned = true) ==
      @["0", "1", "2", "3", "4"], "includePinned opts into closing pinned tabs")

# Pinned tabs render with their pin indicator and drop indicator active.
pbar.render(font, pbar.bounds)

# Active tab stays visible when tabs are opened, closed and the bar resizes.
let obar = newTabBar()
obar.setBounds(rect(0, 0, 400, 32))
for i in 0 ..< 8:
  discard obar.addTab($i, "overflow" & $i)
obar.updateLayout(font)
check(obar.setActiveTab("7"), "activate last overflow tab")
obar.updateLayout(font)
let activeTab = obar.tabs[obar.tabIndex("7")]
check(activeTab.bounds.x >= obar.bounds.x and
      activeTab.bounds.x + activeTab.bounds.w <= obar.bounds.x + obar.bounds.w,
      "opening/activating a tab reveals it in overflow")
obar.setBounds(rect(0, 0, 240, 32))
obar.tabsDirty = true
obar.updateLayout(font)
let resizedActive = obar.tabs[obar.tabIndex("7")]
check(resizedActive.bounds.x >= obar.bounds.x and
      resizedActive.bounds.x + resizedActive.bounds.w <= obar.bounds.x + obar.bounds.w,
      "resizing reveals the active tab")
let beforeWiden = obar.scrollOffset
obar.setBounds(rect(0, 0, 500, 32))
obar.tabsDirty = true
obar.updateLayout(font)
check(obar.scrollOffset <= beforeWiden, "widening bar reduces scroll offset")
let widenedActive = obar.tabs[obar.tabIndex("7")]
check(widenedActive.bounds.x >= obar.bounds.x and
      widenedActive.bounds.x + widenedActive.bounds.w <= obar.bounds.x + obar.bounds.w,
      "active tab stays visible after widening")

echo "tab overflow tests passed"
