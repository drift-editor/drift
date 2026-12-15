## Interaction controller, deterministic hit testing, and editor region tests.
import uirelays/[screen, coords, input]
import ../src/ui/node
import ../src/app/hit_test
import ../src/app/interaction
import ../src/widgets/synedit

var failures = 0
proc check(name: string; cond: bool; detail = "") =
  if cond:
    echo "  PASS  ", name
  else:
    inc failures
    echo "  FAIL  ", name, (if detail.len > 0: " -- " & detail else: "")

block interactionLifecycle:
  var c = newInteractionController()
  check("starts idle", not c.hasActive and c.active.kind == ikNone)
  let empty = HitResult(valid: false, target: HitTarget(kind: hkEmpty,
    paneId: -1, cursor: curDefault, interactive: false))
  check("empty region defaults to arrow", c.resolveCursor(empty) == curDefault)
  let textHit = HitResult(valid: true, point: point(10, 10),
    target: HitTarget(kind: hkEditorText, paneId: 0, cursor: curIbeam,
                      interactive: true))
  check("hit target supplies cursor", c.resolveCursor(textHit, curIbeam) == curIbeam)
  check("begin starts active capture",
        c.beginInteraction(ikEditorSelect, "editor-0", LeftButton,
                           point(10, 10), curIbeam, paneId = 0))
  check("active state is explicit",
        c.hasActive and c.active.state == isActive and c.pointerCaptured)
  check("second begin is rejected while active",
        not c.beginInteraction(ikWidgetDrag, "other", LeftButton,
                               point(1, 1), curHand))
  let handHit = HitResult(valid: true, point: point(50, 50),
    target: HitTarget(kind: hkControl, paneId: -1, cursor: curHand,
                      interactive: true))
  check("active interaction owns cursor",
        c.resolveCursor(handHit, curHand) == curIbeam)
  check("first move transitions Active -> Dragging",
        c.updateInteraction(point(12, 10)) and c.active.state == isDragging and
        c.active.lastPos == point(12, 10))
  check("dragging stays dragging", c.updateInteraction(point(20, 12)) and
        c.active.state == isDragging)
  let ended = c.endInteraction(point(30, 12))
  check("end releases capture and returns interaction",
        ended.kind == ikEditorSelect and c.active.kind == ikNone and
        not c.hasActive and c.pointer.pos == point(30, 12) and
        LeftButton notin c.pointer.pressed)

  check("new interaction can start after end",
        c.beginInteraction(ikResizeSidebar, "sidebarResize", LeftButton,
                           point(5, 5), curSizeWE))
  discard c.updateInteraction(point(8, 5))
  let cancelled = c.cancelInteraction()
  check("cancel returns to idle and clears pressed state",
        cancelled.kind == ikResizeSidebar and not c.hasActive and
        c.pointer.pressed == {})
  c.setHover(textHit, true)
  c.pointer.pressed.incl RightButton
  discard c.cancelPointerState()
  check("cancelPointerState clears pressed and hover",
        c.pointer.pressed == {} and not c.hover.hit.valid and not c.hover.inside)

block deterministicHitTest:
  var root = newNode("root")
  root.bounds = rect(0, 0, 100, 100)
  var a = newNode("a")
  a.bounds = rect(0, 0, 50, 50)
  a.zIndex = 1
  root.addChild(a)
  var b = newNode("b")
  b.bounds = rect(0, 0, 50, 50)
  b.zIndex = 1
  root.addChild(b)
  check("equal z: later child wins deterministically",
        hitTestNode(root, 10, 10).id == "b")
  a.zIndex = 2
  check("higher z wins", hitTestNode(root, 10, 10).id == "a")
  b.visible = false
  check("hidden nodes are skipped", hitTestNode(root, 10, 10).id == "a")
  check("parent is returned in uncovered area",
        hitTestNode(root, 90, 90).id == "root")
  check("outside root is invalid", not hitTest(root, -1, 5).valid)
  let res = hitTest(root, 10, 10, proc(n: Node, x, y: int): HitTarget =
    HitTarget(kind: hkControl, nodeId: n.id, bounds: n.bounds,
              cursor: curHand, interactive: true))
  check("classifier controls target classification",
        res.valid and res.target.kind == hkControl and
        res.target.nodeId == "a" and res.target.cursor == curHand)

block editorRegions:
  const LineH = 16
  fontRelays = FontRelays(
    openFont: proc (path: string; size: int; style: FontStyles;
                    metrics: var FontMetrics): Font =
      metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: LineH)
      Font(1),
    closeFont: proc (f: Font) = discard,
    getFontMetrics: proc (f: Font): FontMetrics =
      FontMetrics(ascent: 12, descent: 4, lineHeight: LineH),
    measureText: proc (f: Font; text: string): TextExtent =
      TextExtent(w: text.len * 8, h: LineH),
    drawText: proc (f: Font; x, y: int; text: string;
                    fg, bg: Color): TextExtent =
      TextExtent(w: text.len * 8, h: LineH))
  drawRelays = DrawRelays(
    fillRect: proc (r: Rect; color: Color) = discard,
    drawLine: proc (x1, y1, x2, y2: int; color: Color) = discard,
    drawPoint: proc (x, y: int; color: Color) = discard,
    loadImage: proc (path: string): Image = Image(0),
    freeImage: proc (img: Image) = discard,
    drawImage: proc (img: Image; src, dst: Rect) = discard)
  var m: FontMetrics
  let font = openFont("", 16, m)
  let area = rect(0, 0, 400, 160)
  var ed = createSynEdit(font)
  ed.showLineNumbers = true
  var text = ""
  for i in 0 ..< 40: text.add "line " & $i & "\L"
  ed.setText(text)
  ed.render(area, showCursor = false)
  let textX = area.x + ed.padding.x + ed.spaceForLines() + 4
  check("line number gutter is distinct",
        ed.regionAt(area, 2, 8) == serLineNumber)
  check("text content is recognized",
        ed.regionAt(area, textX + 2, area.y + ed.padding.y + 2) == serText)
  check("scrollbar column is recognized",
        ed.regionAt(area, area.x + area.w - 5, 20) == serScrollbar)
  check("area below visible rows is empty",
        ed.regionAt(area, textX + 2, area.y + area.h - 2) == serEmpty)
  ed.showLineNumbers = false
  check("gutter without line numbers is recognized",
        ed.regionAt(area, 2, 8) == serGutter)

if failures > 0:
  echo failures, " FAILURE(S)"
  quit(1)
echo "All interaction tests passed!"
