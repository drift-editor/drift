## Centralized hit testing over the node tree.
##
## The tree is re-tested front-to-back with deterministic tie breaking: higher
## zIndex wins, and later children sit above earlier siblings at equal depth.

import std/algorithm
import uirelays
import uirelays/coords
import ../ui/node

proc hitTestNode*(root: Node; x, y: int): Node =
  if root == nil or not root.visible or not root.bounds.contains(point(x, y)):
    return nil
  if root.children.len > 0:
    var entries: seq[tuple[index: int; node: Node]] = @[]
    for i, child in root.children:
      entries.add((i, child))
    entries.sort(proc(a, b: tuple[index: int; node: Node]): int =
      result = cmp(b.node.zIndex, a.node.zIndex)
      if result == 0:
        result = cmp(b.index, a.index))
    for entry in entries:
      let hit = hitTestNode(entry.node, x, y)
      if hit != nil:
        return hit
  root

proc defaultTarget*(node: Node): HitTarget =
  if node == nil:
    return HitTarget(kind: hkEmpty, paneId: -1, cursor: curDefault,
                     interactive: false)
  result = HitTarget(
    kind: node.hitKind,
    nodeId: node.id,
    bounds: node.bounds,
    paneId: node.paneId,
    cursor: curDefault,
    interactive: node.hitKind notin {hkEmpty, hkEditorEmpty, hkPanelBackground,
                                      hkOverlayBackground, hkWelcome})
  if node.hitKind == hkControl or node.hitKind == hkTab:
    result.cursor = curHand
  elif node.hitKind == hkResizeHandle or node.hitKind == hkSplitter:
    result.cursor = curDefault

proc hitTest*(root: Node; x, y: int;
              classify: proc(node: Node; x, y: int): HitTarget = nil): HitResult =
  result = HitResult(valid: false, point: point(x, y),
                     target: HitTarget(kind: hkEmpty, paneId: -1,
                                       cursor: curDefault, interactive: false))
  let node = hitTestNode(root, x, y)
  if node == nil:
    return
  result.valid = true
  result.node = node
  if classify != nil:
    result.target = classify(node, x, y)
  else:
    result.target = defaultTarget(node)
