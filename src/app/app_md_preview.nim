## Markdown preview lifecycle, source sync and link navigation.
## Included into app.nim after app_panes so pane/buffer helpers are in scope.

proc workspaceRoot(app: App): string

proc isMarkdownBuffer(app: App, idx: int): bool =
  if idx < 0 or idx >= app.buffers.len:
    return false
  let b = app.buffers[idx]
  if b.isImage or b.diffPath.len > 0 or b.mdPreview != nil:
    return false
  if b.path.len > 0:
    return isMarkdownPath(b.path) or fileExtToLanguage(b.path.splitFile.ext) == langMarkdown
  return b.ed.lang == langMarkdown

proc markdownBaseDir(app: App, sourcePath: string): string =
  if sourcePath.len > 0:
    return sourcePath.parentDir()
  return app.workspaceRoot()

proc findSourceBufferForPreview(app: App, pv: MarkdownPreview,
                               previewBufferId: int): int =
  # Match by stored source buffer id, ignoring the preview buffer itself.
  for i, b in app.buffers:
    if i >= 0 and app.buffers[i].id != previewBufferId and b.mdPreview == nil and
       b.id == (app.buffers[previewBufferId].mdPreviewSourceId):
      return i
  # Fallback: reconnected by path (source buffer may have been closed and reopened).
  if pv.sourcePath.len > 0:
    let targetPath = normalizedPath(pv.sourcePath)
    for i, b in app.buffers:
      if b.mdPreview == nil and not b.isImage and b.diffPath.len == 0 and
         b.path.len > 0 and normalizedPath(b.path) == targetPath:
        return i
  return -1

proc syncMarkdownPreview(app: App, idx: int) =
  if idx < 0 or idx >= app.buffers.len:
    return
  let pv = app.buffers[idx].mdPreview
  if pv == nil:
    return
  let previewBid = app.buffers[idx].id
  let srcIdx = app.findSourceBufferForPreview(pv, previewBid)
  if srcIdx >= 0:
    let text = app.buffers[srcIdx].ed.fullText()
    if pv.sourceText != text:
      pv.setMarkdown(text)
    let dir = app.markdownBaseDir(app.buffers[srcIdx].path)
    pv.setBaseDir(dir)

proc openMarkdownLink(app: App, baseDir, url: string) =
  if url.len == 0 or url.startsWith("#"):
    return
  let low = url.toLowerAscii()
  if low.startsWith("http://") or low.startsWith("https://") or low.startsWith("mailto:"):
    when defined(macosx):
      discard startProcess("/usr/bin/open", args = [url], options = {poUsePath})
    elif defined(windows):
      discard startProcess("rundll32", args = ["url.dll,FileProtocolHandler", url],
                           options = {poUsePath})
    else:
      discard startProcess("xdg-open", args = [url], options = {poUsePath})
    return
  let target = localPathFromUrl(baseDir, url)
  if target.len > 0 and fileExists(target):
    if isImageFile(target):
      discard app.openBuffer(target)
    else:
      let openedIdx = app.openBuffer(target)
      if openedIdx >= 0:
        let hashIdx = url.find('#')
        if hashIdx >= 0:
          let frag = url[hashIdx + 1 .. ^1].strip
          if frag.len > 1 and (frag[0] == 'L' or frag[0] == 'l') and frag[1 .. ^1].allCharsInSet({'0'..'9'}):
            try:
              let ln = parseInt(frag[1 .. ^1])
              app.buffers[openedIdx].ed.gotoLine(ln, 0)
            except ValueError:
              discard
  elif target.len > 0 and dirExists(target):
    discard
  else:
    if app.notificationManager != nil:
      discard app.notificationManager.warning("File not found: " &
        (if target.len > 0: target else: url))

proc targetSidePaneId(app: App, sourcePaneId: int): int =
  ## Next pane in layout order (without wrapping onto the source pane), or a new
  ## horizontal split to the right of sourcePaneId when sourcePaneId is the last.
  let ids = app.editorTree.paneIds()
  for i, pid in ids:
    if pid == sourcePaneId and i + 1 < ids.len:
      return ids[i + 1]
  let newPaneId = app.nextPaneId
  if app.editorTree.splitPane(sourcePaneId, newPaneId, soHorizontal):
    inc app.nextPaneId
    discard app.ensurePaneTabBar(newPaneId)
    return newPaneId
  return sourcePaneId

proc openMarkdownPreviewFor*(app: App, sourceIdx: int, toSide: bool) =
  if not app.isMarkdownBuffer(sourceIdx):
    if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len and
       app.buffers[app.currentBuffer].mdPreview != nil:
      let curPv = app.buffers[app.currentBuffer].mdPreview
      let mapped = app.findSourceBufferForPreview(curPv, app.buffers[app.currentBuffer].id)
      if mapped >= 0 and app.isMarkdownBuffer(mapped):
        app.openMarkdownPreviewFor(mapped, toSide)
        return
    if app.notificationManager != nil:
      discard app.notificationManager.info("Open a Markdown file to preview it")
    return

  let sourceBufferId = app.buffers[sourceIdx].id
  let sourcePath = app.buffers[sourceIdx].path
  let normSrcPath = if sourcePath.len > 0: normalizedPath(sourcePath) else: ""
  let sourceTitle = if sourcePath.len > 0: sourcePath.extractFilename else: "untitled"
  let ownerPaneId = app.paneIdForBuffer(sourceBufferId)
  let sourcePaneId = if ownerPaneId >= 0: ownerPaneId else: app.activePaneId

  # Find an existing preview buffer for this source.
  var existingIdx = -1
  for i, b in app.buffers:
    if b.mdPreview != nil:
      if normSrcPath.len > 0 and b.mdPreview.sourcePath.len > 0 and
         normalizedPath(b.mdPreview.sourcePath) == normSrcPath:
        existingIdx = i
        break
      if normSrcPath.len == 0 and b.mdPreviewSourceId == sourceBufferId:
        existingIdx = i
        break

  if not toSide:
    if existingIdx >= 0:
      app.switchBuffer(existingIdx)
      app.focus = afEditor
      return
    let baseDir = app.markdownBaseDir(sourcePath)
    let pv = newMarkdownPreview(PreviewFonts(
      ui: app.uiFont, mono: app.font, headings: app.mdHeadingFonts))
    pv.sourcePath = sourcePath
    pv.sourceTitle = sourceTitle
    pv.setBaseDir(baseDir)
    pv.setMarkdown(app.buffers[sourceIdx].ed.fullText())
    let capturedBaseDir = baseDir
    pv.onOpenLink = proc(url: string) = app.openMarkdownLink(capturedBaseDir, url)
    var ed = createSynEdit(app.font, app.editorTheme())
    ed.readOnly = high(int)
    ed.showLineNumbers = false
    let newIdx = app.addAppBuffer(Buffer(
      documentId: -1, ed: ed, path: "", readOnly: true,
      mdPreview: pv, mdPreviewSourceId: sourceBufferId))
    app.switchBuffer(newIdx)
    app.focus = afEditor
    return

  # Open to the side: place preview in the next/right pane and keep source focused.
  let targetPaneId = app.targetSidePaneId(sourcePaneId)
  if targetPaneId == sourcePaneId:
    # Degenerate fallback when splitting failed: fall back to current-pane preview.
    app.openMarkdownPreviewFor(sourceIdx, false)
    return

  let previewBid =
    if existingIdx >= 0:
      app.buffers[existingIdx].id
    else:
      -1

  if previewBid < 0:
    let baseDir = app.markdownBaseDir(sourcePath)
    let pv = newMarkdownPreview(PreviewFonts(
      ui: app.uiFont, mono: app.font, headings: app.mdHeadingFonts))
    pv.sourcePath = sourcePath
    pv.sourceTitle = sourceTitle
    pv.setBaseDir(baseDir)
    pv.setMarkdown(app.buffers[sourceIdx].ed.fullText())
    let capturedBaseDir = baseDir
    pv.onOpenLink = proc(url: string) = app.openMarkdownLink(capturedBaseDir, url)
    var ed = createSynEdit(app.font, app.editorTheme())
    ed.readOnly = high(int)
    ed.showLineNumbers = false
    let prevPane = app.activePaneId
    app.activePaneId = targetPaneId
    let newIdx = app.addAppBuffer(Buffer(
      documentId: -1, ed: ed, path: "", readOnly: true,
      mdPreview: pv, mdPreviewSourceId: sourceBufferId))
    app.activePaneId = prevPane
    let newBid = app.buffers[newIdx].id
    discard app.ensurePaneTabBar(targetPaneId).setActiveTab($newBid)
  else:
    # Remove preview from any other panes that currently list it, then put in target pane.
    for pid in app.editorTree.paneIds():
      if pid != targetPaneId:
        let n = app.editorTree.findPaneNode(pid)
        if n != nil and previewBid in n.pane.bufferIds:
          discard n.pane.removeBuffer(previewBid)
          app.rebuildPaneTabs(pid)
    let targetNode = app.editorTree.findPaneNode(targetPaneId)
    if targetNode != nil:
      targetNode.pane.addBuffer(previewBid, activate = true)
      app.rebuildPaneTabs(targetPaneId)
      discard app.ensurePaneTabBar(targetPaneId).setActiveTab($previewBid)

  # Keep keyboard focus and active tab on the source editor in its own pane.
  let sourceNode = app.editorTree.findPaneNode(sourcePaneId)
  if sourceNode != nil:
    if sourceBufferId in sourceNode.pane.bufferIds:
      sourceNode.pane.activeBufferId = sourceBufferId
    app.rebuildPaneTabs(sourcePaneId)
  app.focusPane(sourcePaneId)
  app.focus = afEditor

proc openMarkdownPreview*(app: App, toSide: bool = false) =
  if app.currentBuffer >= 0 and app.currentBuffer < app.buffers.len and
     app.buffers[app.currentBuffer].mdPreview != nil:
    # Invoked while viewing a preview: reuse its source when possible.
    let curIdx = app.currentBuffer
    let pv = app.buffers[curIdx].mdPreview
    let srcIdx = app.findSourceBufferForPreview(pv, app.buffers[curIdx].id)
    if toSide:
      if srcIdx >= 0:
        app.openMarkdownPreviewFor(srcIdx, true)
        return
    else:
      return
  app.openMarkdownPreviewFor(app.currentBuffer, toSide)

proc focusSourceFromPreview(app: App) =
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return
  let pv = app.buffers[app.currentBuffer].mdPreview
  if pv == nil:
    return
  let srcIdx = app.findSourceBufferForPreview(pv, app.buffers[app.currentBuffer].id)
  if srcIdx >= 0:
    app.switchBuffer(srcIdx)
  app.focus = afEditor
