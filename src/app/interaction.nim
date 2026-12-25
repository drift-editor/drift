## Centralized interaction state and lifecycle.
##
## There is one controller per app. It owns pointer state, hover target, focus
## target, active captured interaction and the resolved cursor. Widgets own
## their local selection/editing state; they do not own global interaction
## phases or cursor assignment.

import uirelays
import ../ui/node

type
  AppFocus* = enum
    afEditor
    afFiles
    afGit
    afSearch
    afDebug
    afOutline
    afDebugPanel
    afAiPanel
    afTerminal
    afTabs

  FocusState* = object
    area*: AppFocus
    ownerId*: string
    paneId*: int

  InteractionKind* = enum
    ikNone
    ikEditorSelect
    ikEditorScrollbar
    ikWidgetDrag
    ikResizeSidebar
    ikResizeRightPanel
    ikResizeTerminal
    ikResizeSplit
    ikTabDrag

  InteractionState* = enum
    isIdle
    isActive
    isDragging

  ActiveInteraction* = object
    kind*: InteractionKind
    state*: InteractionState
    ownerId*: string
    button*: MouseButton
    startPos*, lastPos*: Point
    startValue*: int
    paneId*: int
    splitIndex*: int
    cursor*: CursorKind
    pointerCaptured*: bool
    tag*: int
    tabId*: string
    targetPaneId*: int
    dropIndex*: int

  PointerState* = object
    pos*: Point
    pressed*: set[MouseButton]
    insideWindow*: bool

  HoverState* = object
    hit*: HitResult
    inside*: bool

  InteractionController* = ref object
    pointer*: PointerState
    hover*: HoverState
    focus*: FocusState
    active*: ActiveInteraction
    lastEvent*: Event
    consumed*: bool
    cursor*: CursorKind
    cursorApplied*: bool

proc newInteractionController*(): InteractionController =
  result = InteractionController(
    pointer: PointerState(pos: point(0, 0), pressed: {}, insideWindow: true),
    hover: HoverState(hit: HitResult(valid: false,
      target: HitTarget(kind: hkEmpty, paneId: -1, cursor: curDefault,
                        interactive: false)), inside: false),
    focus: FocusState(area: afEditor, ownerId: "", paneId: 0),
    active: ActiveInteraction(kind: ikNone, state: isIdle, paneId: -1,
                              splitIndex: -1, cursor: curDefault),
    cursor: curDefault,
    cursorApplied: false)

proc consume*(c: InteractionController): bool =
  if c == nil or c.consumed: return false
  c.consumed = true
  true

proc isConsumed*(c: InteractionController): bool =
  c != nil and c.consumed

proc hasActive*(c: InteractionController): bool {.inline.} =
  c != nil and c.active.state != isIdle

proc activeKind*(c: InteractionController): InteractionKind {.inline.} =
  if c == nil or c.active.state == isIdle: ikNone else: c.active.kind

proc activeOwner*(c: InteractionController): string {.inline.} =
  if c == nil or c.active.state == isIdle: "" else: c.active.ownerId

proc pointerCaptured*(c: InteractionController): bool {.inline.} =
  hasActive(c) and c.active.pointerCaptured

proc beginInteraction*(c: InteractionController; kind: InteractionKind;
                       ownerId: string; button: MouseButton; pos: Point;
                       cursor: CursorKind; startValue = 0; paneId = -1;
                       splitIndex = -1; tag = 0; tabId = "";
                       targetPaneId = -1; dropIndex = -1): bool =
  ## Start a captured interaction. Returns false if another interaction is
  ## active; callers should end or cancel it explicitly first.
  if c == nil or c.active.state != isIdle:
    return false
  if kind == ikNone:
    return false
  c.active = ActiveInteraction(
    kind: kind,
    state: isActive,
    ownerId: ownerId,
    button: button,
    startPos: pos,
    lastPos: pos,
    startValue: startValue,
    paneId: paneId,
    splitIndex: splitIndex,
    cursor: cursor,
    pointerCaptured: true,
    tag: tag,
    tabId: tabId,
    targetPaneId: targetPaneId,
    dropIndex: dropIndex)
  c.pointer.pressed.incl button
  c.pointer.pos = pos
  c.hover.inside = false
  c.hover.hit.valid = false
  true

proc updateInteraction*(c: InteractionController; pos: Point): bool =
  ## Update an active interaction. First movement transitions Active->Dragging.
  if c == nil or c.active.state == isIdle:
    return false
  c.pointer.pos = pos
  if pos != c.active.lastPos:
    c.active.lastPos = pos
    if c.active.state == isActive:
      c.active.state = isDragging
  true

proc endInteraction*(c: InteractionController; pos: Point): ActiveInteraction =
  ## Finish an active interaction (pointer released). Returns the finished
  ## interaction and releases capture.
  if c == nil or c.active.state == isIdle:
    return ActiveInteraction(kind: ikNone, state: isIdle, paneId: -1,
                             splitIndex: -1, cursor: curDefault)
  result = c.active
  c.pointer.pos = pos
  c.pointer.pressed.excl c.active.button
  c.active = ActiveInteraction(kind: ikNone, state: isIdle, paneId: -1,
                               splitIndex: -1, cursor: curDefault)

proc cancelInteraction*(c: InteractionController): ActiveInteraction =
  ## Cancel an active interaction (focus loss, Escape, interrupted sequence).
  if c == nil or c.active.state == isIdle:
    return ActiveInteraction(kind: ikNone, state: isIdle, paneId: -1,
                             splitIndex: -1, cursor: curDefault)
  result = c.active
  c.pointer.pressed.excl c.active.button
  c.active = ActiveInteraction(kind: ikNone, state: isIdle, paneId: -1,
                               splitIndex: -1, cursor: curDefault)

proc cancelPointerState*(c: InteractionController): ActiveInteraction =
  result = cancelInteraction(c)
  if c != nil:
    c.pointer.pressed = {}
    c.hover.hit.valid = false
    c.hover.inside = false

proc setFocus*(c: InteractionController; area: AppFocus; ownerId = "";
               paneId = -1) =
  if c == nil: return
  c.focus.area = area
  c.focus.ownerId = ownerId
  c.focus.paneId = paneId

proc updatePointer*(c: InteractionController; pos: Point) =
  if c == nil: return
  c.pointer.pos = pos
  c.pointer.insideWindow = true

proc setHover*(c: InteractionController; hit: HitResult; inside: bool) =
  if c == nil: return
  c.hover.hit = hit
  c.hover.inside = inside

proc resolveCursor*(c: InteractionController; hit: HitResult;
                    hitCursor: CursorKind = curDefault): CursorKind =
  ## Single cursor policy: active interaction wins, otherwise the hit target's
  ## resolved cursor, otherwise the platform default.
  if c != nil and c.active.state != isIdle:
    return c.active.cursor
  if hit.valid:
    return hitCursor
  curDefault

proc applyCursor*(c: InteractionController; desired: CursorKind) =
  if c == nil: return
  if not c.cursorApplied or c.cursor != desired:
    c.cursor = desired
    c.cursorApplied = true
    setCursor(desired)
