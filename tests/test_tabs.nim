## Tab bar overflow tests

import uirelays
import ../src/ui/tabs

proc check(condition: bool; message: string) =
  if not condition:
    echo "FAIL: ", message
    quit(1)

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

echo "tab overflow tests passed"
