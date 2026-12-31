## App-level hit target classification.
##
## The node tree answers *which node* is under the pointer. This file turns
## that node and the current layout into a semantic HitTarget (text, gutter,
## line number, scrollbar, control, splitter, empty area, ...). It is the only
## place that knows how editor/tab/panel sub-regions map to targets.

proc hitTestEditorPane(app: App; editorLayout: EditorLayout; node: Node;
                       x, y: int): HitTarget =
  let paneId = node.paneId
  let bounds = app.paneEditorBounds(editorLayout, paneId)
  result = HitTarget(kind: hkEditorEmpty, nodeId: node.id, bounds: bounds,
                     paneId: paneId, cursor: curDefault, interactive: false)
  let paneNode = app.editorTree.findPaneNode(paneId)
  if paneNode == nil:
    return
  let idx = app.bufferIndexById(paneNode.pane.activeBufferId)
  if idx < 0:
    return
  let b = app.buffers[idx]
  if b.diffPath.len > 0 and b.diffView != nil:
    let headerH = 28
    let closeBounds = rect(bounds.x + bounds.w - 24, bounds.y + 4, 20, 20)
    if closeBounds.contains(point(x, y)):
      result = HitTarget(kind: hkEditorControl, nodeId: node.id, bounds: bounds,
                         paneId: paneId, cursor: curHand, interactive: true)
    elif y < bounds.y + headerH:
      result = HitTarget(kind: hkPanelBackground, nodeId: node.id,
                         bounds: bounds, paneId: paneId, cursor: curDefault,
                         interactive: false)
    else:
      result = HitTarget(kind: hkEditorText, nodeId: node.id, bounds: bounds,
                         paneId: paneId, cursor: curIbeam, interactive: true)
    return
  if b.mdPreview != nil:
    result = HitTarget(kind: hkEditorText, nodeId: node.id, bounds: bounds,
                       paneId: paneId, cursor: b.mdPreview.cursorKindAt(x, y),
                       interactive: true)
    return
  if b.isImage:
    result = HitTarget(kind: hkPanelBackground, nodeId: node.id,
                       bounds: bounds, paneId: paneId, cursor: curDefault,
                       interactive: false)
    return
  let region = b.ed.regionAt(bounds, x, y)
  let kind = case region
    of serEmpty: hkEditorEmpty
    of serText: hkEditorText
    of serGutter: hkEditorGutter
    of serLineNumber: hkEditorLineNumber
    of serSelectionHandle: hkEditorSelectionHandle
    of serScrollbar: hkEditorScrollbar
    of serControl: hkEditorControl
  let cursor = case region
    of serText: curIbeam
    of serControl: curHand
    of serEmpty, serGutter, serLineNumber, serSelectionHandle, serScrollbar: curDefault
  result = HitTarget(kind: kind, nodeId: node.id, bounds: bounds,
                     paneId: paneId, cursor: cursor,
                     interactive: region != serEmpty)

proc terminalHeaderHit(app: App; layout: AppLayout; x, y: int): HitTarget =
  let hdr = layout.termHeader
  result = HitTarget(kind: hkResizeHandle, nodeId: "terminalHeader",
                     bounds: hdr, paneId: -1, cursor: curSizeNS,
                     interactive: true)
  let strip = app.bottomTabStrip(hdr)
  let p = point(x, y)
  var onControl = x > hdr.x + hdr.w - 30 or
                  strip.problemsRect.contains(p) or
                  strip.termRect.contains(p) or
                  strip.debugRect.contains(p) or
                  strip.vtermRect.contains(p)
  if not onControl:
    for r in strip.extraSessionRects:
      if r.contains(p): onControl = true; break
  if onControl:
    result.kind = hkControl
    result.cursor = curHand

proc classifyNodeHit(app: App; layout: AppLayout; editorLayout: EditorLayout;
                     node: Node; x, y: int): HitTarget =
  result = HitTarget(kind: hkEmpty, nodeId: node.id, bounds: node.bounds,
                     paneId: node.paneId, cursor: curDefault,
                     interactive: false)
  let id = node.id
  if id.startsWith("editor-") and node.role == nrEditor:
    return app.hitTestEditorPane(editorLayout, node, x, y)
  if id.startsWith("tabBar-"):
    let bar = app.ensurePaneTabBar(node.paneId)
    let hit = bar.hitTest(point(x, y))
    if hit.kind in {thClose, thScrollLeft, thScrollRight}:
      return HitTarget(kind: hkControl, nodeId: id, bounds: node.bounds,
                       paneId: node.paneId, cursor: curHand, interactive: true)
    if hit.kind == thTab:
      return HitTarget(kind: hkTab, nodeId: id, bounds: node.bounds,
                       paneId: node.paneId, cursor: curDefault, interactive: true)
    return HitTarget(kind: hkPanelBackground, nodeId: id, bounds: node.bounds,
                     paneId: node.paneId, cursor: curDefault, interactive: false)
  if id == "editorSplitter":
    var cursor = curSizeNS
    if node.paneId >= 0 and node.paneId < editorLayout.splits.len:
      let entry = editorLayout.splits[node.paneId]
      if entry.node != nil and entry.node.orientation == soHorizontal:
        cursor = curSizeWE
    return HitTarget(kind: hkSplitter, nodeId: id, bounds: node.bounds,
                     paneId: node.paneId, cursor: cursor, interactive: true)
  if id == "inlineSearch":
    if app.searchPanel.hoverInput:
      return HitTarget(kind: hkEditorText, nodeId: id, bounds: node.bounds,
                       cursor: curIbeam, interactive: true)
    if app.searchPanel.hoveredButton >= 0:
      return HitTarget(kind: hkControl, nodeId: id, bounds: node.bounds,
                       cursor: curHand, interactive: true)
    return HitTarget(kind: hkPanelBackground, nodeId: id, bounds: node.bounds,
                     cursor: curDefault, interactive: false)
  if id == "sidebarResize" or id == "rightPanelResize":
    return HitTarget(kind: hkResizeHandle, nodeId: id, bounds: node.bounds,
                     cursor: curSizeWE, interactive: true)
  if id == "gitPanel":
    var cursor = curDefault
    if app.gitPanel.hoverCommitInput: cursor = curIbeam
    elif app.gitPanel.hoverRefresh or app.gitPanel.hoverStagedHeader or
         app.gitPanel.hoverUnstagedHeader or app.gitPanel.hoverCommitBtn or
         app.gitPanel.hoverActionKind.len > 0 or app.gitPanel.hoverFilePath.len > 0:
      cursor = curHand
    return HitTarget(kind: if cursor == curDefault: hkPanelBackground else: hkControl,
                     nodeId: id, bounds: node.bounds, cursor: cursor,
                     interactive: cursor != curDefault)
  if id == "searchPanel":
    var cursor = curDefault
    if app.searchPanel.hoverInput: cursor = curIbeam
    elif app.searchPanel.hoveredButton >= 0 or app.searchPanel.hoveredGroupIndex >= 0 or
         app.searchPanel.hoveredResult >= 0: cursor = curHand
    return HitTarget(kind: if cursor == curDefault: hkPanelBackground else: hkControl,
                     nodeId: id, bounds: node.bounds, cursor: cursor,
                     interactive: cursor != curDefault)
  if id == "debugSidebar":
    let interactive = app.debugSidebar.hoverBtn.len > 0 or app.debugSidebar.hoverRow >= 0
    return HitTarget(kind: if interactive: hkControl else: hkPanelBackground,
                     nodeId: id, bounds: node.bounds,
                     cursor: if interactive: curHand else: curDefault,
                     interactive: interactive)
  if id == "outlinePanel":
    let interactive = app.outlinePanel.hoverRefresh or app.outlinePanel.hoverRow >= 0
    return HitTarget(kind: if interactive: hkControl else: hkPanelBackground,
                     nodeId: id, bounds: node.bounds,
                     cursor: if interactive: curHand else: curDefault,
                     interactive: interactive)
  if id == "fileExplorer":
    let interactive = app.fileExplorer.hoveredNode != nil
    return HitTarget(kind: if interactive: hkControl else: hkPanelBackground,
                     nodeId: id, bounds: node.bounds,
                     cursor: if interactive: curHand else: curDefault,
                     interactive: interactive)
  if id == "aiPanel":
    var cursor = curDefault
    if app.aiPanel.hoverAgentMenu or app.aiPanel.hoverSendButton or app.aiPanel.hoverModelMenu or
       app.aiPanel.hoverPlanMode or app.aiPanel.hoverVariants:
      cursor = curHand
    elif app.aiPanel.hoverInput:
      cursor = curIbeam
    return HitTarget(kind: if cursor == curDefault: hkPanelBackground else: hkControl,
                     nodeId: id, bounds: node.bounds, cursor: cursor,
                     interactive: cursor != curDefault)
  if id == "terminal":
    return HitTarget(kind: hkEditorText, nodeId: id, bounds: node.bounds,
                     paneId: -1, cursor: curIbeam, interactive: true)
  if id == "terminalHeader":
    return app.terminalHeaderHit(layout, x, y)
  if id == "welcomeScreen":
    var cursor = curDefault
    for section in app.welcomeScreen.sections:
      for item in section.items:
        if item.isHovered: cursor = curHand
    return HitTarget(kind: hkWelcome, nodeId: id, bounds: node.bounds,
                     cursor: cursor, interactive: true)
  if id in ["contextMenu", "lspMenu", "branchMenu"]:
    return HitTarget(kind: hkControl, nodeId: id, bounds: node.bounds,
                     cursor: curHand, interactive: true)
  if id in ["titleBarButtons", "editorActions"]:
    return HitTarget(kind: hkControl, nodeId: id, bounds: node.bounds,
                     cursor: curHand, interactive: true)
  if id in ["aiSection", "lspSection", "remoteSection", "branchSection", "diagSection",
            "lineEndingSection", "encodingSection", "terminalSection"]:
    return HitTarget(kind: hkStatusSection, nodeId: id, bounds: node.bounds,
                     cursor: curHand, interactive: true)
  if id == "diagPanel" or id == "debugPanel" or id == "statusBar":
    return HitTarget(kind: hkPanelBackground, nodeId: id, bounds: node.bounds,
                     cursor: curDefault, interactive: false)
  # Generic fallback for future interactive controls: any node with a mouse
  # handler gets a generic control target and hand cursor.
  if node.onMouseDown != nil or node.onMouseWheel != nil:
    return HitTarget(kind: hkControl, nodeId: id, bounds: node.bounds,
                     cursor: curHand, interactive: true)
  result = HitTarget(kind: node.hitKind, nodeId: id, bounds: node.bounds,
                     paneId: node.paneId, cursor: curDefault,
                     interactive: node.hitKind notin {hkEmpty, hkEditorEmpty,
                                                       hkPanelBackground,
                                                       hkOverlayBackground,
                                                       hkWelcome})

proc hitTestAt*(app: App; layout: AppLayout; editorLayout: EditorLayout;
                x, y: int): HitResult =
  if app.rootNode == nil:
    return HitResult(valid: false, point: point(x, y),
                     target: HitTarget(kind: hkEmpty, paneId: -1,
                                       cursor: curDefault, interactive: false))
  let root = app.rootNode
  hitTest(root, x, y, proc(node: Node; px, py: int): HitTarget =
    app.classifyNodeHit(layout, editorLayout, node, px, py))
