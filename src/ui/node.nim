## Lightweight node tree for event routing in uirelays.
## Rendering stays immediate-mode; input routing and hit testing use this tree.

import std/strutils
import uirelays
import uirelays/input

type
  MouseEventKind* = enum
    mkDown
    mkMove
    mkWheel
    mkUp

  NodeRole* = enum
    nrGeneric
    nrEditor
    nrTabBar
    nrSplitter
    nrResizeHandle
    nrPanel
    nrStatusBar
    nrOverlay
    nrWelcome

  HitKind* = enum
    hkEmpty
    hkEditorText
    hkEditorGutter
    hkEditorLineNumber
    hkEditorSelectionHandle
    hkEditorEmpty
    hkEditorScrollbar
    hkEditorControl
    hkControl
    hkTab
    hkSplitter
    hkResizeHandle
    hkPanelBackground
    hkOverlayBackground
    hkStatusSection
    hkWelcome

  HitTarget* = object
    kind*: HitKind
    nodeId*: string
    bounds*: Rect
    paneId*: int
    cursor*: CursorKind
    interactive*: bool

  Node* = ref object
    id*: string
    bounds*: Rect
    zIndex*: int
    visible*: bool
    focus*: bool
    children*: seq[Node]
    parent*: Node
    role*: NodeRole
    paneId*: int
    hitKind*: HitKind
    onMouseDown*: proc(n: Node, e: Event): bool
    onMouseMove*: proc(n: Node, e: Event): bool
    onMouseUp*: proc(n: Node, e: Event): bool
    onMouseWheel*: proc(n: Node, e: Event): bool

  HitResult* = object
    valid*: bool
    point*: Point
    target*: HitTarget
    node*: Node

proc newNode*(id: string): Node =
  Node(id: id, visible: true, zIndex: 0, focus: false, role: nrGeneric,
       paneId: -1, hitKind: hkEmpty)

proc addChild*(parent, child: Node) =
  if parent == nil or child == nil: return
  child.parent = parent
  parent.children.add(child)

proc findNodeById*(root: Node; id: string): Node =
  if root == nil: return nil
  if root.id == id: return root
  for child in root.children:
    let found = findNodeById(child, id)
    if found != nil: return found
  nil

proc bubbleMouse*(target: Node, e: Event, kind: MouseEventKind): bool =
  if target == nil:
    return false
  var chain: seq[Node]
  var n = target
  while n != nil:
    chain.add(n)
    n = n.parent

  for i in countdown(chain.high, 0):
    let node = chain[i]
    let consumed = case kind
      of mkDown:
        if node.onMouseDown != nil: node.onMouseDown(node, e) else: false
      of mkMove:
        if node.onMouseMove != nil: node.onMouseMove(node, e) else: false
      of mkUp:
        if node.onMouseUp != nil: node.onMouseUp(node, e) else: false
      of mkWheel:
        if node.onMouseWheel != nil: node.onMouseWheel(node, e) else: false
    if consumed:
      return true
  false

proc dump*(root: Node, indent: int = 0) =
  if root == nil: return
  let prefix = spaces(indent * 2)
  stderr.writeLine(prefix & root.id & " z=" & $root.zIndex & " visible=" & $root.visible & " bounds=" & $root.bounds)
  for child in root.children:
    dump(child, indent + 1)
