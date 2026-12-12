import ../src/editor/pane_tree

proc check(condition: bool; message: string) =
  if not condition:
    echo "FAIL: ", message
    quit(1)

var root = newEditorPaneTree()
root.pane.addBuffer(10)
root.pane.addBuffer(11)
check(root.pane.activeBufferId == 11, "new buffer becomes active")

check(root.splitPane(0, 1, soHorizontal, 11), "split right")
check(root.paneIds() == @[0, 1], "horizontal split creates two panes")
check(root.findPaneNode(1).pane.bufferIds == @[11], "split clones the active tab reference")
check(root.findPaneNode(0).pane.bufferIds == @[10, 11], "source tabs are preserved")

var layout = root.layoutEditor(PaneBounds(x: 100, y: 40, w: 1004, h: 600))
check(layout.panes.len == 2, "two pane bounds")
check(layout.panes[0].bounds == PaneBounds(x: 100, y: 40, w: 500, h: 600), "left bounds")
check(layout.panes[1].bounds == PaneBounds(x: 604, y: 40, w: 500, h: 600), "right bounds")
check(layout.splits.len == 1, "horizontal splitter")

layout.splits[0].resizeSplit(350, 40)
check(abs(root.ratio - 0.25) < 0.001, "splitter updates ratio")
layout = root.layoutEditor(PaneBounds(x: 100, y: 40, w: 1004, h: 600))
check(layout.panes[0].bounds.w == 250, "resized first pane")
check(layout.panes[1].bounds.w == 750, "resized second pane")

check(root.splitPane(1, 2, soVertical, 11), "split down")
layout = root.layoutEditor(PaneBounds(x: 0, y: 0, w: 1000, h: 804))
check(layout.panes.len == 3, "nested split creates three panes")
check(root.paneIds() == @[0, 1, 2], "depth-first pane order")
check(root.nextPaneId(0) == 1, "next pane")
check(root.nextPaneId(2) == 0, "next pane wraps")
check(root.previousPaneId(0) == 2, "previous pane wraps")

var moved = root.findPaneNode(0)
var target = root.findPaneNode(2)
check(moved.pane.removeBuffer(10), "remove moved tab from source")
target.pane.addBuffer(10)
check(moved.pane.bufferIds == @[11], "source retains other tabs")
check(target.pane.bufferIds == @[11, 10], "target receives moved tab")
check(moved.pane.activeBufferId == 11, "source selects neighboring tab")

check(root.removePane(1), "close nested pane")
check(root.paneIds() == @[0, 2], "closing pane collapses split")
check(root.findPaneNode(2).pane.bufferIds == @[11, 10], "remaining pane state survives close")
layout = root.layoutEditor(PaneBounds(x: 0, y: 0, w: 800, h: 600))
check(layout.panes.len == 2 and layout.splits.len == 1, "layout collapses with pane tree")

check(root.removePane(0), "remove first root child")
check(root.paneIds() == @[2], "last pane remains")
check(root.removePane(2), "remove last pane")
check(root == nil, "empty tree is represented explicitly")

echo "pane tree tests passed"
