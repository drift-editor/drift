type
  SplitOrientation* = enum
    soHorizontal
    soVertical

  EditorPane* = object
    id*: int
    bufferIds*: seq[int]
    activeBufferId*: int

  EditorPaneNodeKind* = enum
    epnLeaf
    epnSplit

  EditorPaneNode* = ref object
    case kind*: EditorPaneNodeKind
    of epnLeaf:
      pane*: EditorPane
    of epnSplit:
      orientation*: SplitOrientation
      ratio*: float
      first*, second*: EditorPaneNode

  PaneBounds* = object
    x*, y*, w*, h*: int

  PaneLayoutEntry* = object
    paneId*: int
    bounds*: PaneBounds

  SplitLayoutEntry* = object
    node*: EditorPaneNode
    bounds*: PaneBounds
    container*: PaneBounds

  EditorLayout* = object
    panes*: seq[PaneLayoutEntry]
    splits*: seq[SplitLayoutEntry]

const SplitterSize* = 4

proc newEditorPane*(id: int): EditorPane =
  EditorPane(id: id, bufferIds: @[], activeBufferId: -1)

proc newEditorPaneTree*(paneId = 0): EditorPaneNode =
  EditorPaneNode(kind: epnLeaf, pane: newEditorPane(paneId))

proc findPaneNode*(node: EditorPaneNode; paneId: int): EditorPaneNode =
  if node == nil:
    return nil
  case node.kind
  of epnLeaf:
    if node.pane.id == paneId:
      return node
  of epnSplit:
    result = findPaneNode(node.first, paneId)
    if result != nil:
      return result
    return findPaneNode(node.second, paneId)

proc splitPane*(node: EditorPaneNode; paneId, newPaneId: int;
                orientation: SplitOrientation; sourceBufferId = -1): bool =
  let target = findPaneNode(node, paneId)
  if target == nil or target.kind != epnLeaf or findPaneNode(node, newPaneId) != nil:
    return false
  let original = target.pane
  var created = newEditorPane(newPaneId)
  if sourceBufferId >= 0 and sourceBufferId in original.bufferIds:
    created.bufferIds.add(sourceBufferId)
    created.activeBufferId = sourceBufferId
  let replacement = EditorPaneNode(
    kind: epnSplit,
    orientation: orientation,
    ratio: 0.5,
    first: EditorPaneNode(kind: epnLeaf, pane: original),
    second: EditorPaneNode(kind: epnLeaf, pane: created)
  )
  target[] = replacement[]
  true

proc removePane*(root: var EditorPaneNode; paneId: int): bool =
  if root == nil:
    return false
  if root.kind == epnLeaf:
    if root.pane.id == paneId:
      root = nil
      return true
    return false
  for child in [root.first, root.second]:
    if child.kind == epnLeaf and child.pane.id == paneId:
      let sibling = if child == root.first: root.second else: root.first
      root[] = sibling[]
      return true
  if removePane(root.first, paneId) or removePane(root.second, paneId):
    return true
  false

proc paneIds*(node: EditorPaneNode): seq[int] =
  if node == nil:
    return @[]
  case node.kind
  of epnLeaf:
    result.add(node.pane.id)
  of epnSplit:
    result = paneIds(node.first)
    result.add(paneIds(node.second))

proc nextPaneId*(node: EditorPaneNode; currentPaneId: int): int =
  let ids = paneIds(node)
  if ids.len == 0:
    return -1
  for i, id in ids:
    if id == currentPaneId:
      return ids[(i + 1) mod ids.len]
  ids[0]

proc previousPaneId*(node: EditorPaneNode; currentPaneId: int): int =
  let ids = paneIds(node)
  if ids.len == 0:
    return -1
  for i, id in ids:
    if id == currentPaneId:
      return ids[(i - 1 + ids.len) mod ids.len]
  ids[0]

proc addBuffer*(pane: var EditorPane; bufferId: int; activate = true) =
  if bufferId notin pane.bufferIds:
    pane.bufferIds.add(bufferId)
  if activate or pane.activeBufferId < 0:
    pane.activeBufferId = bufferId

proc removeBuffer*(pane: var EditorPane; bufferId: int): bool =
  let idx = pane.bufferIds.find(bufferId)
  if idx < 0:
    return false
  pane.bufferIds.delete(idx)
  if pane.activeBufferId == bufferId:
    pane.activeBufferId = if pane.bufferIds.len == 0: -1 else:
      pane.bufferIds[min(idx, pane.bufferIds.high)]
  true

proc layoutEditor*(node: EditorPaneNode; bounds: PaneBounds): EditorLayout =
  if node == nil:
    return
  case node.kind
  of epnLeaf:
    result.panes.add(PaneLayoutEntry(paneId: node.pane.id, bounds: bounds))
  of epnSplit:
    let ratio = clamp(node.ratio, 0.2, 0.8)
    if node.orientation == soHorizontal:
      let available = max(0, bounds.w - SplitterSize)
      let firstW = max(0, int(available.float * ratio))
      let secondW = max(0, available - firstW)
      result = layoutEditor(node.first, PaneBounds(x: bounds.x, y: bounds.y, w: firstW, h: bounds.h))
      let right = layoutEditor(node.second, PaneBounds(
        x: bounds.x + firstW + SplitterSize, y: bounds.y, w: secondW, h: bounds.h))
      result.panes.add(right.panes)
      result.splits.add(right.splits)
      result.splits.add(SplitLayoutEntry(node: node, bounds: PaneBounds(
        x: bounds.x + firstW, y: bounds.y, w: min(SplitterSize, bounds.w), h: bounds.h),
        container: bounds))
    else:
      let available = max(0, bounds.h - SplitterSize)
      let firstH = max(0, int(available.float * ratio))
      let secondH = max(0, available - firstH)
      result = layoutEditor(node.first, PaneBounds(x: bounds.x, y: bounds.y, w: bounds.w, h: firstH))
      let bottom = layoutEditor(node.second, PaneBounds(
        x: bounds.x, y: bounds.y + firstH + SplitterSize, w: bounds.w, h: secondH))
      result.panes.add(bottom.panes)
      result.splits.add(bottom.splits)
      result.splits.add(SplitLayoutEntry(node: node, bounds: PaneBounds(
        x: bounds.x, y: bounds.y + firstH, w: bounds.w, h: min(SplitterSize, bounds.h)),
        container: bounds))

proc resizeSplit*(entry: SplitLayoutEntry; x, y: int) =
  if entry.node == nil or entry.node.kind != epnSplit:
    return
  if entry.node.orientation == soHorizontal:
    let available = max(1, entry.container.w - SplitterSize)
    entry.node.ratio = clamp((x - entry.container.x).float / available.float, 0.2, 0.8)
  else:
    let available = max(1, entry.container.h - SplitterSize)
    entry.node.ratio = clamp((y - entry.container.y).float / available.float, 0.2, 0.8)
