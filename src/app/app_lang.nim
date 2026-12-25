## Language id mapping, LSP-server resolution, bracket matching.

proc langToString(lang: SourceLanguage): string =
  case lang
  of langNim: "Nim"
  of langCpp: "C++"
  of langCsharp: "C#"
  of langC: "C"
  of langJava: "Java"
  of langJs: "JavaScript"
  of langXml: "XML"
  of langHtml: "HTML"
  of langConsole: "Console"
  of langPython: "Python"
  of langRust: "Rust"
  of langMarkdown: "Markdown"
  of langBash: "Bash"
  of langJson: "JSON"
  of langDockerfile: "Dockerfile"
  of langNone: "Plain Text"


proc lspServerForLanguage(app: App, lang: string): string =
  ## Resolve the configured LSP server for a language, falling back to the
  ## legacy single `lspServer` value for Nim or when the per-language table
  ## is empty.
  if lang.len == 0:
    return ""
  if app.config.lspServers.hasKey(lang):
    return app.config.lspServers[lang]
  if lang == "nim" and app.config.lspServer.len > 0:
    return app.config.lspServer
  return ""



proc findMatchingBracketPair*(text: string; startOff: int):
                              tuple[at, match: int] =
  ## Find the bracket/quote pair at or immediately before `startOff`.
  ## Returns (at, match), or (-1, -1) when there is no matching pair.
  result = (-1, -1)
  if text.len == 0:
    return
  var off = clamp(startOff, 0, text.len)
  const brackets = {'(', ')', '[', ']', '{', '}'}
  const quotes = {'"', '\'', '`'}
  var pos = -1
  if off < text.len and text[off] in (brackets + quotes):
    pos = off
  elif off > 0 and text[off - 1] in (brackets + quotes):
    pos = off - 1
  if pos < 0:
    return
  let ch = text[pos]
  if ch in quotes:
    var lineStart = pos
    while lineStart > 0 and text[lineStart - 1] != '\L': dec lineStart
    var lineEnd = pos
    while lineEnd < text.len and text[lineEnd] != '\L': inc lineEnd
    var positions: seq[int] = @[]
    var i = lineStart
    while i < lineEnd:
      if text[i] == ch:
        var backslashes = 0
        var j = i - 1
        while j >= lineStart and text[j] == '\\':
          inc backslashes
          dec j
        if backslashes mod 2 == 0:
          positions.add i
      inc i
    var idx = -1
    for k, qpos in positions:
      if qpos == pos:
        idx = k
        break
    if idx < 0: return
    let other = if idx mod 2 == 0: idx + 1 else: idx - 1
    if other >= 0 and other < positions.len:
      result = (pos, positions[other])
    return
  let openToClose = {'(': ')', '[': ']', '{': '}'}.toTable()
  let closeToOpen = {')': '(', ']': '[', '}': '{'}.toTable()
  var targetOpen = '\x00'
  var direction = 0
  if ch in openToClose:
    targetOpen = ch
    direction = 1
  elif ch in closeToOpen:
    targetOpen = closeToOpen[ch]
    direction = -1
  if direction == 0:
    return
  var depth = 1
  var i = pos + direction
  while i >= 0 and i < text.len:
    let c = text[i]
    if direction == 1:
      let targetClose = openToClose[targetOpen]
      if c == targetOpen:
        inc depth
      elif c == targetClose:
        dec depth
        if depth == 0:
          result = (pos, i)
          return
    else:
      if c == ch:
        inc depth
      elif c == targetOpen:
        dec depth
        if depth == 0:
          result = (pos, i)
          return
    i += direction


proc updateBracketMatchMarkers(app: App) =
  ## Highlight the bracket under the cursor and its matching pair.
  if not app.config.bracketHighlight:
    if app.lastBracketBuffer >= 0 and app.lastBracketBuffer < app.buffers.len:
      app.bufferMarkers[app.lastBracketBuffer].setMarkers(msBracketMatch, @[])
      applyMarkers(app.buffers[app.lastBracketBuffer].ed, app.bufferMarkers[app.lastBracketBuffer])
    app.lastBracketBuffer = -1
    app.lastBracketCursorOff = -1
    return
  if app.currentBuffer < 0 or app.currentBuffer >= app.buffers.len:
    if app.lastBracketBuffer >= 0 and app.lastBracketBuffer < app.buffers.len:
      app.bufferMarkers[app.lastBracketBuffer].setMarkers(msBracketMatch, @[])
      applyMarkers(app.buffers[app.lastBracketBuffer].ed, app.bufferMarkers[app.lastBracketBuffer])
    app.lastBracketBuffer = -1
    app.lastBracketCursorOff = -1
    return

  let b = app.buffers[app.currentBuffer]
  if b.isImage:
    return
  if app.lastBracketCacheId >= 0 and
     app.lastBracketBuffer == app.currentBuffer and
     app.lastBracketCacheId == b.ed.cacheId and
     app.lastBracketCursorPos == b.ed.cursor:
    return
  let text = b.ed.fullText()
  let off = offsetAtLineCol(text, b.ed.currentLine, b.ed.currentCol)
  app.lastBracketCacheId = b.ed.cacheId
  app.lastBracketCursorPos = b.ed.cursor
  if app.lastBracketBuffer != app.currentBuffer or app.lastBracketCursorOff != off:
    # Clear previous buffer markers
    if app.lastBracketBuffer >= 0 and app.lastBracketBuffer < app.buffers.len and app.lastBracketBuffer != app.currentBuffer:
      app.bufferMarkers[app.lastBracketBuffer].setMarkers(msBracketMatch, @[])
      applyMarkers(app.buffers[app.lastBracketBuffer].ed, app.bufferMarkers[app.lastBracketBuffer])

    var markers: seq[tuple[a, b: int, color: uirelays.Color]] = @[]
    let pair = findMatchingBracketPair(text, off)
    if pair.match >= 0:
      let accent = currentTheme.getColor(tcAccent)
      markers.add((pair.at, pair.at + 1, accent))
      markers.add((pair.match, pair.match + 1, accent))
    app.bufferMarkers[app.currentBuffer].setMarkers(msBracketMatch, markers)
    applyMarkers(app.buffers[app.currentBuffer].ed, app.bufferMarkers[app.currentBuffer])
    app.lastBracketBuffer = app.currentBuffer
    app.lastBracketCursorOff = off



