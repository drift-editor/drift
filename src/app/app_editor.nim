proc gotoMatchingBracket*(app: App): bool =
  ## Jump the active editor caret to the matching bracket or quote.
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    return false
  let b = app.buffers[app.currentBuffer]
  if b.isImage or (b.diffPath.len > 0 and b.diffView != nil):
    return false
  let text = b.ed.fullText()
  let off = offsetAtLineCol(text, b.ed.currentLine, b.ed.currentCol)
  let pair = findMatchingBracketPair(text, off)
  if pair.match < 0:
    return false
  app.buffers[app.currentBuffer].ed.gotoOffset(pair.match)
  app.updateStatus()
  true

proc handleEditorInput*(app: App; paneId: int; e: Event;
                        editorLayout: EditorLayout; focused: bool): bool =
  ## Route one input event to a normal (non-diff, non-image) editor pane.
  let node = app.editorTree.findPaneNode(paneId)
  if node == nil:
    return false
  let idx = app.bufferIndexById(node.pane.activeBufferId)
  if idx < 0:
    return false
  let b = app.buffers[idx]
  if b.isImage or (b.diffPath.len > 0 and b.diffView != nil):
    return false
  let bounds = app.paneEditorBounds(editorLayout, paneId)
  if e.kind == NoEvent:
    return false

  var edEvent = e
  let isActive = paneId == app.activePaneId
  if isActive and app.config.autoCloseBrackets and app.focus == afEditor and
     not b.readOnly:
    let acEd = addr app.buffers[idx].ed
    if edEvent.kind == TextInputEvent:
      var text = ""
      for c in edEvent.text:
        if c == '\0': break
        text.add c
      if text.len == 1:
        let ch = text[0]
        # With a selection, SynEdit.insertChar knows how to wrap openers and
        # replace closers; intercepting here would destroy the selection.
        if not acEd[].hasSelection():
          if shouldSkipOver(acEd[], ch):
            acEd[].gotoPos(acEd[].cursor + 1)
            edEvent = default Event
          elif shouldAutoClose(acEd[], ch):
            let closing = pairClose(ch)
            if closing != '\0':
              let insertPos = acEd[].cursor
              acEd[].insertText($ch & $closing)
              acEd[].gotoPos(insertPos + 1)
              edEvent = default Event
    elif edEvent.kind == KeyDownEvent and edEvent.key == KeyBackspace and
         edEvent.mods == {}:
      if shouldDeletePair(acEd[]):
        if acEd[].deletePair():
          edEvent = default Event

  let immediate = app.buffers[idx].ed.handleInput(edEvent, bounds, focused)
  app.syncDocumentViews()
  app.editorInputActive = true
  app.editorInputPaneId = paneId
  app.editorInputEvent = edEvent
  app.editorInputImmediate = immediate
  true

proc finishEditorInput*(app: App; editorLayout: EditorLayout) =
  ## Resolve click/hover actions after the render pass has mapped coordinates.
  if not app.editorInputActive:
    return
  app.editorInputActive = false
  let paneId = app.editorInputPaneId
  let e = app.editorInputEvent
  let node = app.editorTree.findPaneNode(paneId)
  if node == nil:
    return
  let idx = app.bufferIndexById(node.pane.activeBufferId)
  if idx < 0:
    return
  let bounds = app.paneEditorBounds(editorLayout, paneId)
  let edAct = app.buffers[idx].ed.postRenderAction(
    e, bounds, app.editorInputImmediate)
  if paneId != app.activePaneId:
    return
  case edAct.kind
  of ctrlHover:
    if e.kind == MouseMoveEvent and app.lspThread != nil and
       app.lspThread.isReady.load(moAcquire) and app.buffers[idx].path.len > 0:
      let lang = languageIdFor(app.buffers[idx].path)
      if lang == app.lspLanguage and app.lspServerForLanguage(lang).len > 0:
        if edAct.pos != app.hoverPendingPos:
          app.hoverPendingPos = edAct.pos
          let (line, col) = bufferPosToLineCol(app.buffers[idx].ed.fullText(), edAct.pos)
          app.hoverPendingLine = line
          app.hoverPendingCol = col
          app.hoverPendingTick = getTicks() + 400
  of ctrlClick:
    if app.lspThread != nil and app.lspThread.isReady.load(moAcquire) and
       app.buffers[idx].path.len > 0:
      let lang = languageIdFor(app.buffers[idx].path)
      if lang == app.lspLanguage and app.lspServerForLanguage(lang).len > 0:
        let (line, col) = bufferPosToLineCol(app.buffers[idx].ed.fullText(), edAct.pos)
        app.lspThread.requestDefinition(app.buffers[idx].path, line, col)
  of noAction, closeLine, phantomClick:
    if e.kind == MouseMoveEvent:
      app.clearPendingHover()

proc renderEditorPane*(app: App; paneEntry: PaneLayoutEntry;
                       editorLayout: EditorLayout) =
  ## Paint one editor pane. Input routing and interaction ownership live in
  ## app_interaction.nim; this proc only presents current state.
  let paneId = paneEntry.paneId
  let node = app.editorTree.findPaneNode(paneId)
  let bounds = app.paneEditorBounds(editorLayout, paneId)
  if node == nil:
    return
  let idx = app.bufferIndexById(node.pane.activeBufferId)
  if idx < 0:
    if app.screen == asWorkspace:
      discard drawText(app.font, bounds.x + 12, bounds.y + 12,
                       "No file open", color(150, 150, 150), color(0, 0, 0, 0))
    return

  let isActive = paneId == app.activePaneId
  let b = app.buffers[idx]
  if b.diffPath.len > 0 and b.diffView != nil:
    b.diffView.render(bounds, app.font, isActive and app.focus == afEditor)
  elif b.isImage:
    if b.image != nil:
      let availW = bounds.w.float
      let availH = bounds.h.float
      let imgW = b.imageWidth.float
      let imgH = b.imageHeight.float
      var drawW = imgW
      var drawH = imgH
      if imgW > availW or imgH > availH:
        let scale = min(availW / imgW, availH / imgH)
        drawW = imgW * scale
        drawH = imgH * scale
      let dstX = bounds.x + int((availW - drawW) / 2)
      let dstY = bounds.y + int((availH - drawH) / 2)
      discard drawImageData(b.image,
        rect(dstX, dstY, max(1, int(drawW)), max(1, int(drawH))))
  else:
    let ed = addr app.buffers[idx].ed
    ed[].render(bounds, showCursor = isActive and app.focus == afEditor)

    let cid = ed[].cacheId
    if cid != app.lastColorScanCacheIds[idx]:
      app.lastColorScanCacheIds[idx] = cid
      let full = ed[].fullText()
      app.bufferLines[idx] = full.splitLinesKeep()
      let colors = scanColorHighlights(full)
      app.bufferMarkers[idx].setMarkers(msColorHighlight, colors)
      applyMarkers(app.buffers[idx].ed, app.bufferMarkers[idx])
      applyLineDecorations(app, idx)

    if ed[].changed != app.buffers[idx].lastChanged:
      app.buffers[idx].lastChanged = ed[].changed
      app.updateBufferTab(idx)
      if idx == app.currentBuffer:
        app.updateTitle()
        app.updateStatus()
    if ed[].changed:
      app.buffers[idx].lastEditTick = getTicks()

    let sticky = computeStickyLines(app.bufferLines[idx], ed[].firstLine, 5)
    if sticky.len > 0:
      let lineH = fontLineSkip(app.font)
      let gutterW = if ed[].showLineNumbers: ed[].spaceForLines() else: 0
      let stickyBg = currentTheme.getColor(tcBackground)
      let stickyBorder = currentTheme.getColor(tcBorder)
      let lineNumC = currentTheme.getColor(tcTextSecondary)
      for i, sl in sticky:
        let y = bounds.y + i * lineH
        let textX = bounds.x + gutterW + 4
        fillRect(rect(bounds.x, y, bounds.w, lineH), stickyBg)
        fillRect(rect(bounds.x, y + lineH - 1, bounds.w, 1), stickyBorder)
        if ed[].showLineNumbers:
          discard drawText(app.font, bounds.x + 2, y + 2, $(sl.line + 1), lineNumC, color(0, 0, 0, 0))
        let textColor = currentTheme.getColor(tcText)
        drawHighlightedLine(app.font, textX, y + 2, sl.text, ed[].theme, textColor)

    let hasScrollBar = ed[].span > 0 and ed[].span.Natural <= app.bufferLines[idx].len
    if hasScrollBar and app.lastDiffLines[idx].len > 0:
      let trackX = bounds.x + bounds.w - ScrollBarWidth
      let trackH = bounds.h.float
      let totalLines = app.bufferLines[idx].len + ed[].span
      if totalLines > 0:
        let markerW = ScrollBarWidth - 4
        let markerX = trackX + 2
        for dl in app.lastDiffLines[idx]:
          let lineRatio = clamp(dl.line.float / totalLines.float, 0.0, 1.0)
          let markerY = bounds.y + int(lineRatio * trackH)
          let markerH = max(2, int(trackH / totalLines.float))
          let markerColor = case dl.kind
            of 'A': currentTheme.getColor(tcSuccess)
            of 'M': currentTheme.getColor(tcWarning)
            of 'D': currentTheme.getColor(tcError)
            else: currentTheme.getColor(tcTextSecondary)
          fillRect(rect(markerX, markerY, markerW, markerH), markerColor)

      let lineH = fontLineSkip(app.font)
      let contentH = float(totalLines * lineH)
      let gripTrackH = float(bounds.h - 2)
      let ratio = float(bounds.h) / contentH
      let gripH = clamp(int(gripTrackH * ratio), 20, int(gripTrackH))
      let scrollArea = gripTrackH - float(gripH)
      let maxScroll = float(max(0, app.bufferLines[idx].len - max(ed[].span, 1)))
      let posRatio = if maxScroll > 0: float(ed[].firstLine) / maxScroll else: 0.0
      let gripY = clamp(int(scrollArea * posRatio) + bounds.y + 1,
                        bounds.y + 1, bounds.y + bounds.h - gripH - 1)
      let gripRect = rect(trackX, gripY, ScrollBarWidth - 2, gripH)
      fillRect(gripRect, currentTheme.getColor(tcTextSecondary))
