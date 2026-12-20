## Debug bottom-panel layout: sections stay in order and the console input
## remains anchored at the bottom without overlapping other sections.
import uirelays
import uirelays/input
import ../src/ui/[debug_panel, theme]

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

proc hasSize(r: Rect): bool =
  r.w > 0 and r.h > 0

proc overlaps(a, b: Rect): bool =
  hasSize(a) and hasSize(b) and
    a.x < b.x + b.w and a.x + a.w > b.x and
    a.y < b.y + b.h and a.y + a.h > b.y

proc checkLayout(label: string; layout: DebugPanelLayout; bounds: Rect) =
  let sections = [layout.statusRect, layout.stackHeaderRect,
                  layout.stackContentRect, layout.varHeaderRect,
                  layout.varContentRect, layout.consoleHeaderRect,
                  layout.consoleContentRect, layout.inputFieldRect]
  for r in sections:
    if hasSize(r):
      check(r.x >= bounds.x and r.x + r.w <= bounds.x + bounds.w,
            label & ": section stays within horizontal bounds")
      check(r.y >= bounds.y and r.y + r.h <= bounds.y + bounds.h,
            label & ": section stays within vertical bounds")
  for i in 0 ..< sections.len:
    for j in i + 1 ..< sections.len:
      check(not overlaps(sections[i], sections[j]),
            label & ": sections do not overlap")
  if hasSize(layout.consoleContentRect) and hasSize(layout.inputFieldRect):
    check(layout.consoleContentRect.y + layout.consoleContentRect.h <=
          layout.inputDividerY,
          label & ": console output ends above the input divider")
  if hasSize(layout.inputFieldRect):
    check(layout.inputFieldRect.y + layout.inputFieldRect.h ==
          bounds.y + bounds.h - 4,
          label & ": input field is anchored at the bottom")
    check(layout.inputDividerY < layout.inputFieldRect.y,
          label & ": divider sits above the input field")

let bounds = rect(0, 300, 900, 176)  # Default bottom panel minus its header.

# Empty debug session at default panel height.
let empty = computeDebugPanelLayout(bounds, 0, 0, 0)
checkLayout("empty default", empty, bounds)
check(empty.statusRect.h > 0, "empty default: status visible")
check(empty.stackHeaderRect.h > 0, "empty default: call stack header visible")
check(empty.varHeaderRect.h > 0, "empty default: variables header visible")
check(empty.consoleHeaderRect.h > 0, "empty default: console header visible")
check(empty.stackContentRect.h == 0, "empty default: empty stack has no area")
check(empty.varContentRect.h == 0, "empty default: empty variables has no area")
check(empty.consoleContentRect.h > 0,
      "empty default: console content absorbs remaining height")
check(empty.inputFieldRect.h == DbgInputHeight,
      "empty default: input field keeps its full height")

# Populated debug session at default and taller panel heights.
let populated = computeDebugPanelLayout(bounds, 8, 12, 10)
checkLayout("populated default", populated, bounds)
check(populated.stackContentRect.h > 0, "populated default: stack content visible")
check(populated.varContentRect.h > 0, "populated default: variables content visible")
check(populated.consoleContentRect.h > 0, "populated default: console content visible")

let tallBounds = rect(0, 200, 900, 260)
let tall = computeDebugPanelLayout(tallBounds, 8, 12, 10)
checkLayout("populated tall", tall, tallBounds)
check(tall.stackContentRect.h > populated.stackContentRect.h,
      "taller panel gives stack more room")
check(tall.varContentRect.h > populated.varContentRect.h,
      "taller panel gives variables more room")

# Medium height keeps status, console, input; stack/variables collapse.
let mediumBounds = rect(0, 300, 900, 100)
let medium = computeDebugPanelLayout(mediumBounds, 8, 12, 10)
checkLayout("medium", medium, mediumBounds)
check(medium.statusRect.h > 0, "medium: status visible")
check(medium.stackHeaderRect.h == 0 and medium.varHeaderRect.h == 0,
      "medium: stack/variables headers hidden before they overlap")
check(medium.consoleHeaderRect.h > 0, "medium: console header visible")
check(medium.consoleContentRect.h > 0, "medium: console content visible")
check(medium.inputFieldRect.h == DbgInputHeight, "medium: input still visible")

# Minimum terminal height keeps status and input without overlap.
let smallBounds = rect(0, 300, 700, 76)
let small = computeDebugPanelLayout(smallBounds, 8, 12, 10)
checkLayout("small", small, smallBounds)
check(small.statusRect.h > 0, "small: status visible")
check(small.consoleHeaderRect.h == 0, "small: console header hidden when it cannot fit")
check(small.inputFieldRect.h == DbgInputHeight, "small: input remains usable")

# Clicking the rendered input field focuses it and accepts text.
let panel = newDebugPanel()
var focusCalls = 0
panel.onInputFocus = proc() = inc focusCalls
let field = empty.inputFieldRect
check(panel.handleMouse(Event(kind: MouseDownEvent,
                              x: field.x + 6,
                              y: field.y + field.h div 2,
                              button: LeftButton, clicks: 1), bounds),
      "input click is handled")
check(panel.inputFocused, "input click focuses the field")
check(focusCalls == 1, "input click invokes onInputFocus")
var textEvent = Event(kind: TextInputEvent)
textEvent.text[0] = 'p'
textEvent.text[1] = 'x'
textEvent.text[2] = '\0'
check(panel.handleTextInput(textEvent), "typed text is accepted")
check(panel.inputText == "px", "typed text lands in the input field")
var evaluated = ""
panel.onEvaluate = proc(expr: string) = evaluated = expr
panel.submitInput()
check(evaluated == "px", "submitted expression reaches onEvaluate")
check(panel.inputText.len == 0, "input clears after submission")
check(panel.output.len >= 1 and panel.output[^1] == "> px",
      "console records the submitted expression")

echo "All debug panel tests passed!"
